---
title: 署名・セキュリティと運用
description: Kura の AWS Signature Version 4 署名、Shiki ホストポリシーと接続制約、エラーハンドリング、および検査済み範囲を解説します。
---

このページでは、Kura 内部の署名計算、Shiki の実行ポリシーとネットワーク制約、エラー処理・再試行の方針、そして現在の検査済み範囲をまとめます。

## AWS Signature Version 4 署名

Kura はすべてのリクエストおよび期限付き URL に対して、**AWS Signature Version 4（`AWS4-HMAC-SHA256`）** の署名を `std.crypto.hmac_sha256` と `std.hash.sha256` で直接計算します。

### 署名に含まれる要素

- **スコープ**：`<YYYYMMDD>/<region>/s3/aws4_request`（UTC 基準）
- **時刻ヘッダー**：`x-amz-date`（基本 ISO 8601 形式 `YYYYMMDDTHHMMSSZ`）
- **ペイロードハッシュ（`x-amz-content-sha256`）**：
  - `bucket.put`：本文バイト列の SHA-256（サーバー側で内容整合性を照合）
  - `kura.upload` / 期限付き URL：`UNSIGNED-PAYLOAD`
  - `get` / `open` / `open_range` / `head` / `delete` / `list`：空バイト列の SHA-256（`e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`）
- **一時認証情報**：`with_token` で設定したトークンは、通常リクエストでは `x-amz-security-token` ヘッダー、期限付き URL では `X-Amz-Security-Token` クエリパラメータとして署名に含まれます。
- **URI とクエリの正規化**：`encode_path` が `/` を残しつつ各セグメントをパーセントエンコードし、`encode_query` がキー・値をエンコードしたうえで昇順ソートします。

低レベルの署名計算関数（`Signer`、`canonical_request`、`signature`、`encode_path`、`encode_query`）もトップレベルから公開されているため、独自の検証やテストにも利用できます。

```shiki
import kura
import std.hash
import std.time

let keys = kura.credentials("AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")?
let now = time.parse("2013-05-24T00:00:00Z")?
let digest = hash.sha256_text("")?
let headers = [
  ("host", "examplebucket.s3.amazonaws.com"),
  ("range", "bytes=0-9"),
  ("x-amz-content-sha256", digest),
  ("x-amz-date", "20130524T000000Z"),
]
let signer = kura.Signer { credentials: keys, region: "us-east-1", now }
let canonical = kura.canonical_request("GET", kura.encode_path("/test.txt")?, "", headers, digest)
let sig = kura.signature(signer, canonical)?
```

## Shiki ポリシーとネットワーク接続制約

Kura が通信を行う際、Shiki ランタイムのポリシーで次の権限を許可する必要があります。

```json
{
  "dns": ["s3.example.com"],
  "network": ["203.0.113.7:443"],
  "tls": [{ "name": "s3.example.com", "address": "203.0.113.7:443" }],
  "clock": true
}
```

### ホスト名解決と固定 IP の要件

- エンドポイントがホスト名で `.at(...)` を指定していない場合、Kura は `std.net.dns_resolve` で解決した結果から、ポリシーの `network` で許可されている最初のアドレスに接続します。許可されたアドレスが見つからない場合は `Err("the S3 endpoint has no permitted address")` になります。
- `.at("203.0.113.7:443")` で数値の IP アドレスとポートを直接指定するか、エンドポイントに数値 IP を書けば、DNS 解決をスキップできるため `dns` 権限は不要になります。
- **現在の Kura は `network` と `tls` を使う接続方式のため、ホスト名だけでは外部への接続を許可できません。** `network` と `tls[].address` には数値 IP が必要です。そのため、Amazon S3 のように接続先 IP アドレスが変動するサービスへアクセスする場合は、固定 IP アドレスを持つ中継サーバー（リバースプロキシ等）または VPC エンドポイントを経由する構成が必要です。

### バーチャルホスト形式と TLS 証明書

- `bucket.virtual_host()?` を有効にすると、リクエスト先ホスト名・TLS SNI・SigV4 の `Host` ヘッダーがいずれも `<bucket>.<host>`（例：`photos.s3.example.com`）になります。
- ポリシーの `tls[].name` も同様に `<bucket>.<host>` を許可する必要があります。
- プライベート CA や自己署名証明書を使う開発環境では、`tls` エントリに DER 形式のバイト配列として `"ca_der": [...]` を指定できます（`scripts/check-server.sh` が実例になっています）。

### 平文 HTTP・時刻・一時認証情報の注意点

- **平文 HTTP の利用範囲**：`http://` を使うと通信内容だけでなく期限付き URL も通信経路上でそのまま読めます。ローカル開発環境や信頼できる閉域ネットワークの中だけで使用してください。また、`std.web` の仕様上、平文 HTTP では `Host` ヘッダーに接続先の数値アドレス（`IP:PORT`）が使われます。
- **時刻同期（`clock: true`）**：SigV4 署名は現在時刻（UTC）に依存します。実行環境の時計がサーバーと大きくずれていると、サーバーから署名を拒否されます（例：`RequestTimeTooSkewed`）。
- **一時認証情報の更新**：`Credentials.with_token(token)?` はセッショントークンの自動更新を行いません。トークンの有効期限前に新しい認証情報で `Bucket` を作り直してください。
- **ダウンロードサイズ上限**：1 回のダウンロード（`open` / `open_range` / `get`）は、Shiki ポリシーの `stream_limit`（既定 64 MiB、最大 1 GiB）までに制限されます。

## エラーハンドリングと再試行

### `None` と `Err` の区別

| 操作 | オブジェクト不在時 | その他の失敗 |
| --- | --- | --- |
| `get` / `open` / `open_range` | HTTP 404 かつ XML の `<Code>` が `NoSuchKey` のとき `Ok(None)` | `Err("S3 <status> <Code>: <Message>")` |
| `head` | HTTP 404 のとき `Ok(None)`（**バケット不在も `None`**） | `Err("S3 <status>")` |
| `put` / `upload` / `delete` / `list` | —（`delete` は 204/200 で成功） | `Err("S3 <status> <Code>: <Message>")` |

S3 互換サーバーが XML エラー応答（`<Error><Code>...</Code><Message>...</Message></Error>`）を返した場合、Kura はそれを解析して `S3 403 SignatureDoesNotMatch: ...` や `S3 403 AccessDenied: ...` のようにステータスコード・エラーコード・メッセージを含む `Err(String)` に整形します。`HEAD` 応答にはエラー本文がないため `S3 403` のような形式になります。

### 再試行は呼び出し側で制御する

Kura はネットワーク障害や一時的な 5xx 応答に対して**自動再試行を行いません**。冪等な操作（`get`・`head`・`list`・`delete`・`put`）で再試行が必要な場合は、標準ライブラリの `std.retry` などを呼び出し側で組み合わせてください。

## 検査済み範囲

Kura 0.1.0 において確認されている動作範囲は次の通りです。

- **SigV4 署名の一致検証（`tests/sign.shiki`）**：Amazon S3 API リファレンスで公開されている計算例（`Range` ヘッダー付き `GET`、特殊文字 `$` を含む `PUT`、クエリ付き `GET`、バーチャルホスト形式の `GET` 期限付き URL）とバイト単位で完全一致することを単体テストで確認済みです。
- **MinIO に対する統合検査（`scripts/check-server.sh`）**：MinIO（`v0.0.0-20260212201848-7aac2a2c5b7c`）をローカル起動し、`http` / `https` × `interpreter` / `native` の全 4 通りで CI 検査を実施しています。パス形式・バーチャルホスト形式・日本語や記号を含むキー・メタデータ・部分取得・サイズ不一致アップロード時の既存オブジェクト保護・20 MB ストリーミング送受信・ページング一覧・期限付き URL（正常・不正 `Content-Type`・キー改ざん・期限切れ）・誤ったシークレットキーの拒否を含みます。
- **Amazon S3 実環境**：**まだ実環境では検査していません。** 実運用で Amazon S3 へ接続する場合は、固定 IP 中継や VPC エンドポイント構成とあわせて事前の疎通検証を行ってください。
