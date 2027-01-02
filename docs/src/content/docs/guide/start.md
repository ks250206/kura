---
title: 導入と接続設定
description: Kura の導入手順、shiki.toml の依存設定、バケット接続、最小の保存・取得例、および MinIO を使ったローカル検証環境を解説します。
---

Kura（蔵）は、Shiki Edition 2026（Shiki CLI 0.15.2）向けの S3 互換オブジェクトストレージクライアントです。このページでは、プロジェクトへの導入からバケットの作成、最初の保存・取得、MinIO によるローカル検証までを案内します。

## 導入

[Shiki CLI 0.15.2](https://github.com/ks250206/shiki-lang/releases/tag/v0.15.2) を使用します。アプリのディレクトリと同じ親ディレクトリに `kura` リポジトリを配置し、アプリ側で `shiki add` を実行します。

```sh
git clone https://github.com/ks250206/kura.git ../kura
shiki add kura --path ../kura
```

`shiki.toml` には次のように依存が記述されます。

```toml
[package]
name = "my-app"
version = "0.1.0"
edition = "2026"

[dependencies]
kura = { path = "../kura" }
```

## 認証情報とバケットの組み立て

まずアクセスキーとシークレットキーから `Credentials` を作り、バケット名・リージョン・エンドポイント URL と組み合わせて `Bucket` 値を作成します。`kura.bucket` の呼び出し時点ではネットワーク接続を行いません。

```shiki
import kura

let keys = kura.credentials(access_key, secret_key)?
let bucket = kura.bucket("photos", "ap-northeast-1", "https://s3.example.com", keys)?
```

一時的な認証情報（STS 等）を使う場合は `with_token` でセッショントークンを付与できます。自動更新は行われないため、期限前に新しい認証情報で `Bucket` を作り直してください。

```shiki
let temp_keys = kura.credentials(access_key, secret_key)?.with_token(session_token)?
```

### 接続方式のオプション

`Bucket` はイミュータブルな値として扱い、必要に応じて以下の設定を追加できます。

- **バーチャルホスト形式（`bucket.virtual_host()?`）**：デフォルトのパス形式（`https://s3.example.com/photos/...`）ではなく、ホスト名にバケット名を含める形式（`https://photos.s3.example.com/...`）に切り替えます。**HTTPS 専用**であり、平文 HTTP のバケットで呼ぶと `Err` になります。
- **接続先アドレスの直接指定（`bucket.at("203.0.113.7:443")`）**：DNS 解決を行わず、指定した `IP:PORT` に直接接続します。TLS 証明書検証と SigV4 署名の `Host` ヘッダーには引き続きエンドポイント側のホスト名（バーチャルホスト時は `<bucket>.<host>`）が使われます。

```shiki
let bucket = kura.bucket("photos", "ap-northeast-1", "https://s3.example.com", keys)?
  .virtual_host()?
  .at("203.0.113.7:443")
```

### 入力値の検証ルール

`credentials` や `bucket` は不正な値を早期に `Err` で拒否します。

| 項目 | 検証ルール |
| --- | --- |
| `access_key` / `secret_key` | 空でなく、空白を含まない印字可能 ASCII（`0x21`〜`0x7E`）。さらに `access_key` は `/` を含めない |
| `session_token` | 空でなく、空白を含まない印字可能 ASCII（`0x21`〜`0x7E`） |
| `name`（バケット名） | 3〜63 文字、小文字英数字・`-`・`.` のみ。`..` を含まず、先頭・末尾が `.` でないこと |
| `region` | 空でなく、小文字英数字・`-` のみ |
| `endpoint` | `http` または `https` スキームでホストが非空。ユーザー情報・パス（`/` 以外）・クエリ・フラグメントを含めない（既定ポートは HTTPS: 443、HTTP: 80） |

## 最小の保存・取得例

`bucket.put` でメモリ上のバイト列（`Array[Int]`）を保存し、`bucket.get` で上限バイト数を指定して読み込みます。

```shiki
import kura
import std.bytes

async fn example(access_key: String, secret_key: String) -> Result[Unit, String] effects { Async, Clock, Console, Network } {
  let keys = kura.credentials(access_key, secret_key)?
  let bucket = kura.bucket("photos", "ap-northeast-1", "https://s3.example.com", keys)?

  let payload = bytes.utf8("hello from kura")?
  let options = kura.PutOptions { content_type: "text/plain; charset=utf-8", ..kura.put_options() }
  let stored = await bucket.put("notes/hello.txt", payload, options)?
  println("etag: " + stored.etag)

  match await bucket.get("notes/hello.txt", 1048576)? {
    Some(data) => println(bytes.from_utf8(data)?),
    None => println("not found"),
  }
  Ok(())
}
```

環境変数から設定を読み込み、ファイルのアップロード・ダウンロード・一覧・期限付き URL 発行を行う CLI の実例はリポジトリ内の `examples/files/src/main.shiki` に収められています。

## Shiki 実行ポリシーの設定

Kura は `Network` と `Clock` エフェクトを使用します。実行時に渡すポリシー JSON には、接続先の許可と時計（`clock: true`）が必要です。`network` と `tls[].address` には数値の IP アドレスとポートを書きます。

```json
{
  "dns": ["s3.example.com"],
  "network": ["203.0.113.7:443"],
  "tls": [{ "name": "s3.example.com", "address": "203.0.113.7:443" }],
  "clock": true
}
```

- `bucket.at("203.0.113.7:443")` を使う場合や、エンドポイント自体が数値 IP（例：`http://127.0.0.1:9000`）の場合は、DNS 解決を行わないため `dns` は不要です。
- `bucket.virtual_host()?` を使う場合、`tls` の `name` も `photos.s3.example.com` のようにバケット名を含むホスト名に合わせます。
- 1 回のダウンロードの上限はポリシーの `stream_limit`（既定 64 MiB、最大 1 GiB）で決まります。

詳しくは [署名・セキュリティと運用](../signing-and-security/) を参照してください。

## MinIO を使ったローカル検証環境

Kura のリポジトリには、単体テスト用の `scripts/check.sh` と、一時ディレクトリで MinIO を起動して実通信を検査する `scripts/check-server.sh` が用意されています。

```sh
# フォーマット・型検査・リント・SigV4 単体テストを実行
scripts/check.sh

# MinIO をビルドして HTTPS + native モードで統合検査を実行
go install github.com/minio/minio@v0.0.0-20260212201848-7aac2a2c5b7c
MINIO=~/go/bin/minio scripts/check-server.sh https native
```

`scripts/check-server.sh` は第 1 引数に `http` または `https`、第 2 引数に `interpreter` または `native` を受け取ります（Bash・curl・OpenSSL・Python 3 を使用）。HTTPS モードでは OpenSSL で一時的な自己署名証明書を生成し、ポリシーの `tls[].ca_der` に組み込んで、パス形式とバーチャルホスト形式の両方、20 MB のストリーミング送受信、期限付き URL の検証（正しい `Content-Type`・誤った `Content-Type`・改ざんキー・期限切れ）までを一括で検査します。
