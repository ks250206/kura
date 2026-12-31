---
title: オブジェクト操作と一覧取得
description: Kura を使ったオブジェクトの保存（メモリ・ストリーム）、取得、範囲取得、メタデータ確認、削除、およびページング付き一覧取得の使い方を解説します。
---

Kura は、小さなデータをメモリ上で扱う操作と、大きなファイルをメモリに全部載せずに扱うストリーミング操作の両方を提供しています。すべてのネットワーク操作は `Async`・`Clock`・`Network` エフェクトを要求します。

## 操作の一覧

| 操作 | 用途 |
| --- | --- |
| `bucket.put(key, data, options)` | メモリ上のバイト列を保存（SHA-256 をサーバーが照合） |
| `kura.upload(bucket, key, source, size, options)` | `Reader` から最大 5 GiB までストリーム保存 |
| `bucket.get(key, limit)` | 上限 `limit` バイトまでのオブジェクトをメモリに読み込む |
| `bucket.open(key)` | ストリームとしてダウンロードを開始（`Download` を返す） |
| `bucket.open_range(key, first, last)` | `first`〜`last` バイト（両端含む）の部分取得 |
| `bucket.head(key)` | サイズ・Content-Type・ETag・更新日時・メタデータの取得 |
| `bucket.delete(key)` | オブジェクトの削除（存在しなくても成功） |
| `bucket.list(options)` | 最大 1,000 件の一覧取得とページング・プレフィックス集約 |

オブジェクトキー `key` は UTF-8 で **1〜1,024 バイト**である必要があります。`/` を階層区切りとして保持したまま、各セグメントが自動パーセントエンコードされるため、日本語や空白・記号を含むキーもそのまま扱えます。

## 保存：`put` と `upload`

### `PutOptions` でヘッダーとメタデータを指定する

`kura.put_options()` で既定値を作り、必要な項目だけを上書きします。

```shiki
let options = kura.PutOptions {
  content_type: "image/png",
  cache_control: Some("max-age=3600"),
  metadata: [("owner", "ops team"), ("source_id", "batch-42")],
}
```

- `content_type`：既定値は `"application/octet-stream"` です。
- `cache_control`：省略可能（既定 `None`）。指定すると `Cache-Control` ヘッダーとして送信・署名されます。
- `metadata`：ユーザー定義メタデータの `(名前, 値)` 配列です。名前は `x-amz-meta-` プレフィックスを除いた**小文字英数字・`-`・`_`**のみで重複不可、値は先頭・末尾の空白や連続する空白（`"  "`）を含まない印字可能 ASCII（`0x20`〜`0x7E`）である必要があります（連続空白はサーバー間で署名の正規化解釈が異なるため拒否されます）。

### メモリ上のバイト列を保存する（`bucket.put`）

`bucket.put` は送信前に `data` の SHA-256 を計算して `x-amz-content-sha256` ヘッダーに載せるため、転送中の破損をサーバー側で検出できます。

```shiki
let stored = await bucket.put("cats/1.png", data, options)?
println(stored.etag)
if let Some(ver) = stored.version {
  println("version: " + ver)
}
```

戻り値の `Stored` は `etag: String` と、バケットでバージョニングが有効な場合に設定される `version: Option[String]` を持ちます。

### 大きなファイルをストリーム保存する（`kura.upload`）

ファイルなどメモリに全量展開したくないデータは、`Reader` を受け取るトップレベル関数 `kura.upload` を使います（Shiki 0.14.1 のネイティブビルドでは型パラメータ付き `async` メソッドに制約があるため、メソッドではなく関数として提供されています）。

```shiki
import kura
import std.io

async fn upload_file(bucket: kura.Bucket, path: String, key: String, content_type: String) -> Result[kura.Stored, String] effects { Async, Clock, FileSystem, Network } {
  let info = await Fs.metadata(path)?
  let source = await Fs.open_reader(path)?
  defer {
    let _ = await Io.close(source)
  }
  let options = kura.PutOptions { content_type, ..kura.put_options() }
  await kura.upload(bucket, key, source, info.size, options)
}
```

`kura.upload` には次の特徴があります。

- **サイズ上限**：`0` バイトから **5 GiB（`5,368,709,120` バイト）** まで対応します。
- **`Expect: 100-continue` と `Content-Length`**：内部の HTTP/1.1 実装（`wire.put`）が正確な `Content-Length` を宣言し、サーバーの `100 Continue` を待ってから本文を 64 KiB 単位で送信します。ペイロード署名は `UNSIGNED-PAYLOAD` です。
- **サイズ不一致時の安全性**：`source` の実際のバイト数が `size` より短いか長い場合、最後のチャンクをサーバーに送る前に EOF を検証して `Err` を返します。そのため不完全なデータは保存されず、同じキーに既存オブジェクトがあっても上書きされません。

## 取得：`get`・`open`・`open_range`

### メモリに一括読み込みする（`bucket.get`）

小さいオブジェクトは `bucket.get(key, limit)` で取得します。

```shiki
match await bucket.get("cats/1.png", 1048576)? {
  Some(data) => println("received " + data.len().to_string() + " bytes"),
  None => println("not found"),
}
```

- オブジェクトが存在しない場合（HTTP 404 かつエラーコード `NoSuchKey`）は `Ok(None)` を返します。
- サーバーが返した `Content-Length` が `limit` を超える場合は、本文を読まずにストリームを閉じて `Err("the object exceeds <limit> bytes")` を返します。

### ストリームとして受信する（`bucket.open`）

大きなファイルは `bucket.open(key)` で `Option[Download]` を受け取り、`body: TcpStream` を `std.io.copy` などでファイルへ書き出します。

```shiki
import kura
import std.io

const DOWNLOAD_LIMIT: Int = 67108864 // 64 MiB

async fn download_file(bucket: kura.Bucket, key: String, path: String) -> Result[Unit, String] effects { Async, Clock, FileSystem, Network } {
  let found = await bucket.open(key)?.ok_or("no such object")?
  let target = await Fs.create_writer(path)?
  let _ = await io.copy(found.body, target, DOWNLOAD_LIMIT)?
  await Io.close(target)
}
```

`Download` はメタデータ `info: Info` とストリーム `body: TcpStream` を持ちます。通信が途中で途切れた場合は読み込みエラーになります。なお、1 回のダウンロードは Shiki ポリシーの `stream_limit`（既定 64 MiB、最大 1 GiB）までに制限されます。

### 一部のバイト範囲だけ取得する（`bucket.open_range`）

`bucket.open_range(key, first, last)` は `Range: bytes=<first>-<last>` ヘッダーを送り、**`first` から `last` までの両端を含む**バイト範囲を HTTP 206 で取得します。

```shiki
// 先頭から 0, 1, 2 番目の 3 バイトを取得する
match await bucket.open_range("archive/data.bin", 0, 2)? {
  Some(part) => {
    println("part size: " + part.info.size.to_string())
    let chunk = await io.read_to_end(part.body, 1024)?
    println(chunk.len())
  },
  None => println("not found"),
}
```

- `first < 0` または `last < first` の場合は通信前に `Err("invalid byte range")` を返します。
- `part.info.size` にはオブジェクト全体ではなく、取得した範囲のバイト数が入ります。
- オブジェクトの長さを超える範囲を指定した場合は、サーバーの 416 応答を含む `Err` になります。

## メタデータ確認（`bucket.head`）と削除（`bucket.delete`）

### メタデータ確認（`bucket.head`）

本文をダウンロードせずにオブジェクトの情報だけを取得します。

```shiki
match await bucket.head("cats/1.png")? {
  Some(info) => {
    println("size: " + info.size.to_string())
    println("type: " + info.content_type)
    println("etag: " + info.etag)
    println("modified: " + info.modified)
    for (name, value) in info.metadata {
      println("meta " + name + "=" + value)
    }
  },
  None => println("not found"),
}
```

- `info.metadata` のキー名からは `x-amz-meta-` プレフィックスが取り除かれます。
- `HEAD` 応答にはエラー本文がないため、**バケット自体が存在しない場合も 404 として `Ok(None)`** を返します（`get` や `open` は `NoSuchKey` のみを `None` とし、バケット不在 `NoSuchBucket` は `Err` になります）。

### 削除（`bucket.delete`）

```shiki
await bucket.delete("cats/1.png")?
```

サーバーが HTTP 204 または 200 を返せば `Ok(())` になります。対象キーが存在しない場合でも S3 仕様に従い成功します。

## 一覧取得とページング（`bucket.list`）

`bucket.list(options)` は S3 ListObjectsV2（`list-type=2`, `encoding-type=url`）を呼び出し、キーを **UTF-8 バイト順**で返します。1 回の呼び出しで取得できる件数は `limit` で 1〜1,000 件（既定 1,000 件）までです。

### 全ページをたどる

結果が 1 ページに収まらない場合、`page.next` に次のページ用のトークン（`NextContinuationToken`）が `Some(token)` で入ります。これを次回の `ListOptions.from` に渡して繰り返します。

```shiki
async fn list_all(bucket: kura.Bucket, prefix: String) -> Result[Unit, String] effects { Async, Clock, Console, Network } {
  let mut from: Option[String] = None
  loop {
    let page = await bucket.list(kura.ListOptions { prefix, from, ..kura.list_options() })?
    for entry in page.entries {
      println(entry.size.to_string() + "\t" + entry.key)
    }
    from = page.next
    if from.is_none() {
      return Ok(())
    }
  }
}
```

各 `Entry` には `key: String`、`size: Int`、`etag: String`、`modified: String`（サーバーが返す UTC の ISO 8601 文字列）が入ります。XML 内で URL エンコードされた特殊文字（`+`、`&`、`<`、`>`、スペース、日本語など）は自動的にデコードされます。

### 擬似ディレクトリ単位でまとめる（`delimiter`）

`delimiter: Some("/")` を指定すると、`prefix` 直下のオブジェクトが `page.entries` に、それより深い階層に属する共通プレフィックスが `page.prefixes` にまとまります。

```shiki
let page = await bucket.list(kura.ListOptions {
  prefix: "reports/",
  delimiter: Some("/"),
  ..kura.list_options()
})?

// 例: reports/2026/a.pdf, reports/2026/b.pdf がある場合
// page.prefixes に "reports/2026/" が入る
for dir in page.prefixes {
  println("dir: " + dir)
}
```

## 対象外の操作

以下の操作は Kura 0.1.0 の対象外です。

- マルチパートアップロード（5 GiB を超えるオブジェクトや途中からの再開）
- バケットの作成・削除、権限（ACL / バケットポリシー）、ライフサイクル管理
- 条件付き書き込み（`If-Match` / `If-None-Match` 等）、オブジェクトコピー、バージョン ID を指定した取得・削除
