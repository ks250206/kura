---
title: 期限付き URL
description: ブラウザから直接アップロード・ダウンロードするための S3 期限付き URL（Presigned URL）の生成、有効期限、Content-Type 固定、ファイル名指定、セキュリティ上の注意点を解説します。
---

期限付き URL（Presigned URL）を使うと、アクセスキーやシークレットキーを持たないブラウザやクライアントに、特定のオブジェクト・特定の HTTP メソッド・指定した有効期限内だけの操作権限を一時的に渡せます。アプリサーバーを経由せずに大きなファイルを直接 S3 互換ストレージと送受信できるため、帯域やメモリの負荷を抑えられます。

## 基本の使い方：`presign_get` と `presign_put`

現在時刻を `std.time.now()` で取得して署名する便利な非同期メソッドが 2 つ用意されています。どちらも `Async` と `Clock` エフェクトのみを使い、**ネットワーク通信は行いません**。

```shiki
import kura

// 600 秒間だけダウンロードできる URL
let download_url = await bucket.presign_get("reports/2026.pdf", 600)?

// 600 秒間だけ image/png として PUT できる URL
let upload_url = await bucket.presign_put("avatars/42.png", 600, "image/png")?
```

- **有効期限（`seconds`）**：**1 秒〜604,800 秒（7 日間）** の範囲で指定します。範囲外の場合は `Err("expected an expiry of 1 second to 7 days")` になります。
- **アップロード側の条件**：`presign_put` で生成した URL を使うクライアントは、HTTP `PUT` メソッドで送信し、`Content-Type` ヘッダーに**指定した値と完全一致する文字列**を付ける必要があります。異なる `Content-Type` で送るとサーバーが 403 で拒否します。

```js
// ブラウザから期限付き URL へ直接アップロードする例
await fetch(uploadUrl, {
  method: "PUT",
  headers: { "Content-Type": "image/png" },
  body: file,
})
```

## 詳細制御と決定的なテスト：`bucket.presign`

より細かい制御が必要な場合や、固定時刻で再現可能な単体テストを書きたい場合は、同期メソッド `bucket.presign` を直接呼び出します。`now: time.Timestamp` を明示的に渡すため、`Async`・`Clock` エフェクトは不要です。

```shiki
import kura
import std.time

// ダウンロード時にブラウザの保存ファイル名を指定する
let options = kura.Presign {
  download_name: Some("報告書.pdf"),
  ..kura.presign_options()
}
let link = bucket.presign(await time.now()?, "GET", "reports/2026.pdf", 600, options)?
```

### 指定できるメソッドとオプション

| パラメータ | 説明・制約 |
| --- | --- |
| `method` | `"GET"`・`"HEAD"`・`"PUT"`・`"DELETE"` のいずれか（それ以外は `Err`） |
| `seconds` | `1`〜`604800`（1 秒〜7 日） |
| `options.content_type` | **`PUT` 専用**。指定した `Content-Type` を `X-Amz-SignedHeaders=content-type;host` に含めて固定する。値には印字可能 ASCII（前後・連続空白なし）のみ許可 |
| `options.download_name` | **`GET` 専用**。`response-content-disposition=attachment; filename*=UTF-8''<URLエンコード済みファイル名>` を署名対象クエリに追加する |

`GET` に `content_type` を指定したり、`PUT` に `download_name` を指定したりした場合は `Err("content_type is for PUT and download_name is for GET")` になります。

### 一時認証情報との連携

`Credentials.with_token(token)?` でセッショントークンが付与された `Bucket` から期限付き URL を生成すると、`X-Amz-Security-Token` クエリパラメータも自動的に署名へ含まれます。なお、一時認証情報自体の有効期限が URL の `seconds` より先に切れると、URL もその時点で無効になります。

### 署名クエリの構造

生成される URL には、次の SigV4 クエリパラメータが正規順序（キー・値でソート済み）で付与されます。ペイロードハッシュは `UNSIGNED-PAYLOAD` として署名されます。

- `X-Amz-Algorithm=AWS4-HMAC-SHA256`
- `X-Amz-Credential=<access_key>/<YYYYMMDD>/<region>/s3/aws4_request`
- `X-Amz-Date=<YYYYMMDD>T<HHMMSS>Z`
- `X-Amz-Expires=<seconds>`
- `X-Amz-SignedHeaders=host`（`content_type` 指定時は `content-type;host`）
- `X-Amz-Security-Token=...`（セッショントークン設定時のみ）
- `response-content-disposition=...`（`download_name` 指定時のみ）
- `X-Amz-Signature=<64桁の16進署名>`

## 運用とセキュリティ上の注意点

### 1. URL の取り扱いと有効期限

期限付き URL を知っている人は、有効期限が切れるまで認証なしで該当オブジェクトへアクセスできます。

- アプリケーションログやエラーレポート、ブラウザ履歴に残る場所へ URL を出力しないようにしてください。
- 有効期限はユースケースに応じて必要最小限の短さ（例：数十秒〜数分）に設定してください。

### 2. アップロードサイズの検証

S3 の `PUT` 期限付き URL（クエリ署名）では、アップロード可能なファイルサイズの上限を URL 自体に強制できません。ブラウザからのアップロード完了通知を受け取った後に、`bucket.head(key)` で実際の `info.size` や `info.content_type` を確認し、想定外のサイズであれば `bucket.delete(key)` で削除するなどの後検証を行ってください。

### 3. バケットの CORS 設定

ブラウザの `fetch` や `XMLHttpRequest` から別オリジンの S3 互換ストレージへ直接 `PUT` / `GET` を行うには、ストレージ側のバケットで対象オリジン・メソッド（`PUT`, `GET`, `HEAD`）・ヘッダー（`Content-Type` など）を許可する CORS 設定が必要です。

### 4. アプリと利用者で接続先ホスト名が異なる場合

コンテナ内部やプライベートネットワーク上のアプリからは `http://minio:9000` や固定 IP で接続しつつ、ブラウザには `https://files.example.com` でアクセスさせたいケースがあります。SigV4 署名には `Host` ヘッダーが含まれるため、生成後に URL のホスト部分を書き換えると署名が破損します。

この場合は、**利用者向けの公開エンドポイント URL で `kura.bucket` をもう 1 つ作成**し、期限付き URL の生成専用に使ってください（`presign` 系メソッドはネットワーク通信を行わないため、公開エンドポイントへアプリから接続できる必要はありません）。

```shiki
// アプリ内部の読み書き用
let internal = kura.bucket("photos", "ap-northeast-1", "https://s3-internal.example.com", keys)?
  .at("10.0.1.20:443")

// ブラウザへ配る期限付き URL の発行専用（通信は発生しない）
let public_bucket = kura.bucket("photos", "ap-northeast-1", "https://storage.example.com", keys)?
let url = await public_bucket.presign_put("avatars/42.png", 300, "image/png")?
```
