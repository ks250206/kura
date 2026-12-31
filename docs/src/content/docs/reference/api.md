---
title: API リファレンス
description: Kura（蔵）0.1.0 が公開するすべての型・関数・メソッドおよびサブモジュール公開 API のリファレンスです。
---

`import kura` で利用できるトップレベル公開 API（`src/lib.shiki` で再エクスポートされている項目）と、各サブモジュール内の `pub` 項目をすべて記載しています。

> 0.x の間は、公開 API を互換性なく変更することがあります。

---

## 認証情報と署名（`kura` / `src/sign.shiki`）

### `struct Credentials`

S3 互換ストレージへのアクセスキー、シークレットキー、および任意のセッショントークンを保持します（フィールドはすべて非公開）。

```shiki
pub fn credentials(access_key: String, secret_key: String) -> Result[Credentials, String]
```

アクセスキーとシークレットキーから `Credentials` を生成します。どちらも空でなく空白を含まない印字可能 ASCII（`0x21`〜`0x7E`）であり、`access_key` に `/` を含めないことが必要です。不正な場合は `Err("invalid S3 credentials")` を返します。

#### `Credentials` のメソッド

| メソッド | 説明 |
| --- | --- |
| `pub fn with_token(self: Self, token: String) -> Result[Credentials, String]` | 一時認証情報用のセッショントークンを付与した新しい `Credentials` を返す。`token` は非空かつ空白なしの印字可能 ASCII が必要（不正時は `Err("invalid S3 session token")`） |
| `pub fn token(self: Self) -> Option[String]` | 設定されているセッショントークンを返す |

---

### `struct Signer`

リクエスト以外の署名材料をまとめた構造体です。

```shiki
pub struct Signer {
  pub credentials: Credentials,
  pub region: String,
  pub now: time.Timestamp,
}
```

#### `Signer` のメソッド

| メソッド | 説明 |
| --- | --- |
| `pub fn stamp(self: Self) -> Result[String, String]` | UTC の基本 ISO 8601 時刻（例：`20130524T000000Z`）を返す |
| `pub fn scope(self: Self) -> Result[String, String]` | 署名スコープ（例：`20130524/ap-northeast-1/s3/aws4_request`）を返す |
| `pub fn credential(self: Self) -> Result[String, String]` | `<access_key>/<scope>` 形式のクレデンシャル文字列を返す |

---

### 署名ヘルパー関数

```shiki
pub fn encode_path(path: String) -> Result[String, String]
```

オブジェクトパスを `/` 区切りで分割し、各セグメントをパーセントエンコードして再結合します。`/` はそのまま残ります。

```shiki
pub fn encode_query(fields: Array[(String, String)]) -> Result[String, String]
```

`(名前, 値)` の配列をパーセントエンコードし、SigV4 が要求する昇順ソート済みクエリ文字列（`k=v&...`）を返します。

```shiki
pub fn canonical_request(
  method: String,
  path: String,
  query: String,
  headers: Array[(String, String)],
  payload_hash: String,
) -> String
```

AWS Signature Version 4 の正規リクエスト文字列を生成します。`headers` のヘッダー名は小文字である必要があり、渡されたすべてのヘッダーが署名対象になります。

```shiki
pub fn signature(signer: Signer, canonical: String) -> Result[String, String]
```

`signer` と正規リクエスト文字列 `canonical` から、`AWS4-HMAC-SHA256` の 16 進署名文字列（64 文字）を計算します。

---

## バケットと接続設定（`kura` / `src/bucket.shiki`）

### `struct Bucket`

接続先バケットの設定を保持します（フィールドはすべて非公開）。値としてイミュータブルに扱います。

```shiki
pub fn bucket(
  name: String,
  region: String,
  endpoint: String,
  credentials: Credentials,
) -> Result[Bucket, String]
```

`Bucket` を生成します。この時点では通信を行いません。

- `name`：3〜63 文字、小文字英数字・`-`・`.` のみ。`..` や先頭・末尾の `.` は不可（不正時は `Err("invalid bucket name")`）
- `region`：非空、小文字英数字・`-` のみ（不正時は `Err("invalid S3 region")`）
- `endpoint`：`http://` または `https://` で始まるサービス URL（例：`"https://s3.ap-northeast-1.amazonaws.com"`、`"http://127.0.0.1:9000"`）。ユーザー情報・`/` 以外のパス・クエリ・フラグメントは不可

#### 接続設定メソッド

| メソッド | 説明 |
| --- | --- |
| `pub fn at(self: Self, address: String) -> Bucket` | DNS 解決を使わず、指定した数値アドレス（例：`"203.0.113.7:443"`）に接続する新しい `Bucket` を返す。TLS 証明書検証と署名には元のエンドポイントを使う |
| `pub fn virtual_host(self: Self) -> Result[Bucket, String]` | ホスト名にバケット名を含める形式（`https://<name>.<host>`）に切り替えた `Bucket` を返す。HTTPS 専用（HTTP では `Err("a bucket name in the host needs https")`） |

---

## オブジェクト操作（`kura` / `src/bucket.shiki`）

### `struct PutOptions` / `put_options`

```shiki
pub struct PutOptions {
  pub content_type: String = "application/octet-stream",
  pub cache_control: Option[String] = None,
  pub metadata: Array[(String, String)] = [],
}

pub fn put_options() -> PutOptions
```

保存時のヘッダーとユーザー定義メタデータを指定します。

- ヘッダー値は非空の印字可能 ASCII（`0x20`〜`0x7E`）で、先頭・末尾の空白および連続空白（`"  "`）は不可。
- `metadata` のキー名は `x-amz-meta-` プレフィックスを除いた小文字英数字・`-`・`_` のみ、重複不可。

### `struct Stored`

```shiki
pub struct Stored {
  pub etag: String,
  pub version: Option[String],
}
```

`put` / `upload` の成功時に返されます。`version` はバケットでバージョニングが有効な場合に `x-amz-version-id` の値が入ります。

### `struct Info`

```shiki
pub struct Info {
  pub size: Int,
  pub etag: String,
  pub content_type: String,
  pub modified: String,
  pub metadata: Array[(String, String)],
}
```

オブジェクトのメタデータです。

- `size`：`Content-Length` のバイト数（`open_range` では取得範囲のバイト数）
- `etag`：`ETag` ヘッダー値（なければ `""`）
- `content_type`：`Content-Type` ヘッダー値（なければ `""`）
- `modified`：`Last-Modified` の HTTP 日時文字列（なければ `""`）
- `metadata`：`x-amz-meta-` プレフィックスを取り除いた `(名前, 値)` の配列

### `struct Download`

```shiki
pub struct Download {
  pub info: Info,
  pub body: TcpStream,
}
```

`open` / `open_range` が返すストリーミングダウンロードハンドルです。`body` は `Io` または `std.io` で読み込みます。途中で切断された場合はエラーになります。

---

### `Bucket` のオブジェクト操作メソッドと `kura.upload`

オブジェクトキー `key` はすべて UTF-8 で 1〜1,024 バイトである必要があります。

```shiki
pub async fn Bucket.put(
  self: Self,
  key: String,
  data: Array[Int],
  options: PutOptions,
) -> Result[Stored, String] effects { Async, Clock, Network }
```

メモリ上のバイト列を保存します。`data` の SHA-256 を計算して `x-amz-content-sha256` で送信し、サーバー側で照合します。

```shiki
pub async fn upload[R: Reader](
  bucket: Bucket,
  key: String,
  source: R,
  size: Int,
  options: PutOptions,
) -> Result[Stored, String] effects { Async, Clock, Network }
```

`Reader` からメモリに全量展開せずオブジェクトを保存するトップレベル関数です。`size` は `0`〜`5,368,709,120`（5 GiB）かつ `source` の正確なバイト数である必要があります。実際の長さが一致しない場合は最終チャンク送信前に `Err` となり、何も保存されません（既存オブジェクトも変更されません）。

```shiki
pub async fn Bucket.get(
  self: Self,
  key: String,
  limit: Int,
) -> Result[Option[Array[Int]], String] effects { Async, Clock, Network }
```

最大 `limit` バイトまでのオブジェクトをメモリに読み込みます。存在しない場合（404 `NoSuchKey`）は `Ok(None)`、`Content-Length > limit` の場合はストリームを閉じて `Err` を返します。

```shiki
pub async fn Bucket.open(
  self: Self,
  key: String,
) -> Result[Option[Download], String] effects { Async, Clock, Network }
```

ストリーミングダウンロードを開始します。存在しない場合（404 `NoSuchKey`）は `Ok(None)` を返します。

```shiki
pub async fn Bucket.open_range(
  self: Self,
  key: String,
  first: Int,
  last: Int,
) -> Result[Option[Download], String] effects { Async, Clock, Network }
```

`first` から `last` まで（両端を含む）のバイト範囲を HTTP 206 でストリーム取得します。`first < 0` または `last < first` の場合は `Err("invalid byte range")`、オブジェクト不在（404 `NoSuchKey`）は `Ok(None)` を返します。

```shiki
pub async fn Bucket.head(
  self: Self,
  key: String,
) -> Result[Option[Info], String] effects { Async, Clock, Network }
```

`HEAD` リクエストでオブジェクトの `Info` を取得します。404 の場合は `Ok(None)` を返します（エラー本文がないため、バケット不在時も `Ok(None)` です）。

```shiki
pub async fn Bucket.delete(
  self: Self,
  key: String,
) -> Result[Unit, String] effects { Async, Clock, Network }
```

オブジェクトを削除します。サーバーが 204 または 200 を返せば `Ok(())` となり、対象が存在しなくても成功します。

---

## 一覧取得（`kura` / `src/list.shiki`）

### `struct ListOptions` / `list_options`

```shiki
pub struct ListOptions {
  pub prefix: String = "",
  pub delimiter: Option[String] = None,
  pub limit: Int = 1000,
  pub from: Option[String] = None,
}

pub fn list_options() -> ListOptions
```

- `prefix`：前方一致フィルタ（既定 `""`）
- `delimiter`：`"/"` などを指定すると、より深い階層のキーを `Page.prefixes` に集約
- `limit`：1 ページあたりの最大件数（`1`〜`1000`、既定 `1000`）
- `from`：前のページで受け取った `Page.next`（`continuation-token`）

### `struct Entry`

```shiki
pub struct Entry {
  pub key: String,
  pub size: Int,
  pub etag: String,
  pub modified: String,
}
```

一覧の各オブジェクト項目です。`modified` はサーバーが返した UTC の ISO 8601 文字列です。

### `struct Page`

```shiki
pub struct Page {
  pub entries: Array[Entry],
  pub prefixes: Array[String],
  pub next: Option[String],
}
```

1 ページ分の一覧結果です。最終ページでは `next` が `None` になります。

### `Bucket.list`

```shiki
pub async fn Bucket.list(
  self: Self,
  options: ListOptions,
) -> Result[Page, String] effects { Async, Clock, Network }
```

ListObjectsV2 で 1 ページ分のキーを UTF-8 バイト順に取得します。応答 XML は最大 8 MiB（`8,388,608` バイト）、深さ 16 まで解析します。

---

## 期限付き URL（`kura` / `src/presign.shiki`・`src/bucket.shiki`）

### `struct Presign` / `presign_options`

```shiki
pub struct Presign {
  pub content_type: Option[String] = None,
  pub download_name: Option[String] = None,
}

pub fn presign_options() -> Presign
```

- `content_type`：`PUT` 専用。送信側に完全一致を要求する `Content-Type`
- `download_name`：`GET` 専用。ブラウザ保存時のファイル名（`response-content-disposition`）

### `Bucket` の期限付き URL メソッド

```shiki
pub fn Bucket.presign(
  self: Self,
  now: time.Timestamp,
  method: String,
  key: String,
  seconds: Int,
  options: Presign,
) -> Result[String, String]
```

指定した基準時刻 `now` から `seconds` 秒間（`1`〜`604800`）有効な期限付き URL を生成する純粋な同期メソッドです。`method` は `"GET"`・`"HEAD"`・`"PUT"`・`"DELETE"` のいずれかを指定します。

```shiki
pub async fn Bucket.presign_get(
  self: Self,
  key: String,
  seconds: Int,
) -> Result[String, String] effects { Async, Clock }
```

現在時刻から `seconds` 秒間（最長 7 日）有効な `GET` ダウンロード用 URL を生成します。

```shiki
pub async fn Bucket.presign_put(
  self: Self,
  key: String,
  seconds: Int,
  content_type: String,
) -> Result[String, String] effects { Async, Clock }
```

現在時刻から `seconds` 秒間（最長 7 日）有効な `PUT` アップロード用 URL を生成します。送信側は `Content-Type` ヘッダーに同じ `content_type` を付ける必要があります。

---

## サブモジュール公開項目

以下の項目は `src/lib.shiki` からはトップレベルに再エクスポートされていませんが、各サブモジュールで `pub` として定義されています。

### `kura.list`（`src/list.shiki`）

| 関数 | 説明 |
| --- | --- |
| `pub fn list_query(options: ListOptions) -> Result[Array[(String, String)], String]` | `ListOptions` を検証し、ListObjectsV2 用のクエリパラメータ配列を組み立てる（`limit` が `1`〜`1000` 外なら `Err`） |
| `pub fn parse_page(text: String) -> Result[Page, String]` | S3 の `ListBucketResult` XML 文字列（最大 8 MiB・深さ 16）を解析して `Page` を返す |

### `kura.presign`（`src/presign.shiki`）

| 関数 | 説明 |
| --- | --- |
| `pub fn presigned_query(signer: Signer, method: String, target: (String, String), seconds: Int, options: Presign) -> Result[String, String]` | `target = (authority, encoded_path)` に対して SigV4 期限付き URL のクエリ文字列（`X-Amz-Signature` を含む）を生成する |

### `kura.sign`（`src/sign.shiki`）

| 関数 | 説明 |
| --- | --- |
| `pub fn signed_names(headers: Array[(String, String)]) -> String` | ヘッダー配列をソートし、セミコロン区切りの `SignedHeaders` 文字列を返す |
| `pub fn authorization(signer: Signer, method: String, path: String, query: String, headers: Array[(String, String)], payload_hash: String) -> Result[String, String]` | `AWS4-HMAC-SHA256 Credential=...,SignedHeaders=...,Signature=...` 形式の `Authorization` ヘッダー値を生成する |

### `kura.wire`（`src/wire.shiki`）

`std.web` がストリーミング本文に `Content-Length` を付けられない制約を補うための低レベル HTTP/1.1 PUT 実装です。

```shiki
pub struct Reply {
  pub status: Int,
  pub headers: Array[(String, String)],
  pub body: Array[Int],
}

pub async fn put[R: Reader](
  name: Option[String],
  address: String,
  path: String,
  headers: Array[(String, String)],
  source: R,
  size: Int,
) -> Result[Reply, String] effects { Async, Network }
```

`name` が `Some(host)` の場合は `Tcp.connect_tls(host, address)`、`None` の場合は平文 `Tcp.connect(address)` で接続し、`Content-Length`・`Expect: 100-continue`・`Connection: close` を付与して `PUT` を実行します。ヘッダー値から制御文字を除去済みの状態で呼び出す必要があります。応答ヘッダーおよび応答本文の上限は 64 KiB（`65536` バイト）です。
