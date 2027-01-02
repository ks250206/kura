# kura（蔵）

[Shiki](https://github.com/ks250206/shiki-lang) Edition 2026 向けの、S3 互換オブジェクトストレージのクライアントです。

- 保存、取得、削除、一覧と、ファイルの一部だけの取得ができます。
- 大きなファイルを、メモリに全部載せずに送受信できます。
- ブラウザから直接アップロード・ダウンロードするための、期限付き URL を作れます。

署名（AWS Signature Version 4）は、AWS が公開している計算例と一致することを確認しています。読み書きは MinIO で検査しています。**Amazon S3 の実環境では、まだ検査していません。**

## 導入

[Shiki CLI 0.15.2](https://github.com/ks250206/shiki-lang/releases/tag/v0.15.2) を使います。アプリと同じ親ディレクトリにこのリポジトリを置き、アプリ側で実行します。

```sh
git clone https://github.com/ks250206/kura.git ../kura
shiki add kura --path ../kura
```

## 使い方

```shiki
let keys = kura.credentials(access_key, secret_key)?
let bucket = kura.bucket("photos", "ap-northeast-1", "https://s3.example.com", keys)?

let options = kura.PutOptions { content_type: "image/png", ..kura.put_options() }
let stored = await bucket.put("cats/1.png", data, options)?

match await bucket.get("cats/1.png", 1048576)? {
  Some(data) => println(data.len()),
  None => println("not found"),
}
```

| 操作 | 内容 |
| --- | --- |
| `bucket.put(key, data, options)` | メモリ上のバイト列を保存。内容の SHA-256 をサーバーが照合します |
| `kura.upload(bucket, key, source, size, options)` | `Reader` の内容を保存。`size` は正確なバイト数で、最大 5 GiB です |
| `bucket.get(key, limit)` | `limit` バイトまでのオブジェクトをメモリに読み込む |
| `bucket.open(key)` | ダウンロードを開始。`body` を `io.copy` などで読みます |
| `bucket.open_range(key, first, last)` | `first` から `last` までのバイト（両端を含む）だけを取得 |
| `bucket.head(key)` | サイズ、Content-Type、メタデータなどの情報 |
| `bucket.delete(key)` | 削除。オブジェクトがなくても成功します |
| `bucket.list(options)` | 1,000件までの一覧。`page.next` を `from` に渡すと続きを取得します |

- `get`・`open`・`open_range`・`head` は、オブジェクトがなければ `None` を返します。`head` は、バケットがない場合も `None` です。
- それ以外の失敗は `S3 403 AccessDenied: ...` のように、サーバーが返した理由を含む `Err` になります。
- `upload` の `size` が実際の長さと違う場合は `Err` になり、何も保存しません。すでにあるオブジェクトも変わりません。
- 自動では再試行しません。必要なら `std.retry` を使ってください。

ファイルの送受信とページをたどる一覧は、[サンプル](examples/files/src/main.shiki)にあります。

## ブラウザから直接送受信する

```shiki
let download = await bucket.presign_get("reports/2026.pdf", 600)?
let upload = await bucket.presign_put("avatars/42.png", 600, "image/png")?
```

どちらも600秒だけ有効な URL です。期限は最長7日です。アップロードする側は `PUT` で送り、`Content-Type` に同じ値を付けます。ブラウザで使うには、バケット側の CORS の設定も必要です。

ダウンロード時のファイル名を付けるには `presign` を使います。

```shiki
let options = kura.Presign { download_name: Some("報告書.pdf"), ..kura.presign_options() }
let link = bucket.presign(await time.now()?, "GET", "reports/2026.pdf", 600, options)?
```

- URL を知っている人は、期限まで誰でも使えます。ログに残さず、期限は短くしてください。
- アップロードのサイズは制限できません。受け取った後に `head` で確認してください。
- アプリと利用者で接続先の名前が違う場合は、利用者向けの接続先で `kura.bucket` をもう1つ作り、URL の作成に使います。

## 接続の設定

ポリシーには接続先と時計の許可が必要です。`address` は数値の IP アドレスとポートで書きます。

```json
{
  "dns": ["s3.example.com"],
  "network": ["203.0.113.7:443"],
  "tls": [{ "name": "s3.example.com", "address": "203.0.113.7:443" }],
  "clock": true
}
```

- 接続先の IP アドレスは DNS で調べ、`network` で許可したものだけを使います。`bucket.at("203.0.113.7:443")` で直接指定すれば、`dns` は不要です。
- **現在の Kura は `network` と `tls` を使う接続方式のため、ホスト名だけでは外部への接続を許可できません。** Amazon S3 のように IP アドレスが変わるサービスでは、固定の IP アドレスを持つ中継サーバーや VPC エンドポイントが必要です。
- 1回のダウンロードは、ポリシーの `stream_limit`（既定 64 MiB、最大 1 GiB）までです。
- バケット名をホスト名に入れる形式は `bucket.virtual_host()?` で選びます。HTTPS 専用で、`tls` の `name` も `photos.s3.example.com` のようになります。
- 平文の HTTP では、内容も署名付き URL も通信経路から読めます。手元や閉じたネットワークの中だけで使ってください。平文の場合、`Host` には接続先の IP アドレスが入ります。
- 時計が大きくずれていると、サーバーが署名を拒否します。
- 一時的な認証情報は `keys.with_token(token)?` でセッショントークンを付けます。自動では更新しません。

## 対象外

- 分割アップロード。5 GiB を超えるオブジェクトと、途中からの再開には対応しません
- バケットの作成、権限、ライフサイクルの管理
- 条件付きの書き込み、オブジェクトのコピー、バージョンを指定した操作

## 開発

```sh
scripts/check.sh
go install github.com/minio/minio@v0.0.0-20260212201848-7aac2a2c5b7c
MINIO=~/go/bin/minio scripts/check-server.sh https native
```

`check-server.sh` は、一時ディレクトリで MinIO を起動して検査します。引数は `http`・`https` と、`interpreter`・`native` です。Bash、curl、OpenSSL、Python 3 を使います。

## ライセンス

[MIT](LICENSE)
