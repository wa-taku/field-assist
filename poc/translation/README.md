# 翻訳PoC: 用語・数値・否定の正確さと遅延の比較

同じ音声を3つの条件で訳し、どの方式が業務に足りるかを比べます。アプリは不要です。

| 条件 | 方式 |
|---|---|
| A | Gemini 4 Live Translate（用語集なし） |
| B | Gemini 4 Live Translate + 用語集 |
| C | 用語優先モード: 音声認識 → 用語集つきLLM翻訳 → 音声合成 |

対象は日本語・英語・中国語（簡体字、標準語）です。背景と、方式を選ぶ基準は [翻訳のしくみ](../../docs/translation.md#6-専門用語への対応) にあります。アプリと同じ方式での測定は、[別の道具](../../docs/measure-translation.md)で行います。

> **状態:** Geminiへの実接続はまだ行っていません。擬似サーバーで、送信内容と集計の動作だけを確認しています。

## 準備

課金を有効にしたGoogle Cloudのプロジェクトが必要です。

### ブラウザだけで動かす（Cloud Shell）

PCへのインストールやログイン設定が不要なので、最初はこちらが簡単です。

1. GitHubで `main` ブランチを開き、「Code」→「Download ZIP」で保存する
2. [Cloud Shell](https://shell.cloud.google.com/) を開いて対象のプロジェクトを選び、メニューの「アップロード」からZIPを送る
3. 次を実行する

```bash
unzip field-assist-*.zip && cd field-assist-*/poc/translation
gcloud services enable aiplatform.googleapis.com
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
echo $GOOGLE_CLOUD_PROJECT    # プロジェクトIDが出ることを確認する
```

操作しない時間が続くと接続が切れます。その場合は開き直し、同じ `run.py` のコマンドで続きから実行できます。

### 自分のPCで動かす

[gcloud CLI](https://cloud.google.com/sdk/docs/install) とPython 3.11以上が必要です。

```bash
cd poc/translation
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
export GOOGLE_CLOUD_PROJECT=<プロジェクトID>
gcloud auth login
gcloud config set project $GOOGLE_CLOUD_PROJECT
gcloud services enable aiplatform.googleapis.com
gcloud auth application-default login
gcloud auth application-default set-quota-project $GOOGLE_CLOUD_PROJECT
```

無料枠の入力は製品改善に使われるため、AI StudioのAPIキーには対応していません。

## 実行

```bash
python run.py audio                                    # 試験用の音声を合成する（初回のみ）
python run.py run --ids t01,n01,p01 --pairs ja-en      # まず少数で動作確認
python run.py run                                      # 全件（25文 × 4方向 × 3条件 = 300回）
python run.py report                                   # 集計だけやり直す
```

- 既定の方向は 日→英、英→日、日→中、中→日 です。英語と中国語の間は `--pairs en-zh,zh-en` で追加できます。
- 音声は実際の速さで送るため、全件で1時間ほどかかります。費用は、公開料金から計算して数ドル程度の見込みです。
- 途中で止めたり失敗したりしても、同じコマンドで残りだけを実行します。
- モデルは `--llm` や `--tts` などで変更できます。結果を混ぜないよう、`--out-dir` も変えてください。

## 結果の見方

| ファイル | 内容 |
|---|---|
| `out/report.md` | 条件ごとの正答率と遅延 |
| `out/review.csv` | 1文ごとの訳。**「人の判定」の列に○×を記入する** |
| `out/audio/` | 訳の音声 |

- **用語**は、用語集の訳がそのまま出たときだけ正解にします。意味が正しい別の言い方は不正解になります。
- **肯定・否定**の自動判定は、否定の言葉の有無だけを見た目印です。意味が合っているかは、`review.csv` で人が確認してください。

## 用語と音声の差し替え

- `glossary.json` は、一般的な設備保全の用語を並べた**仮の用語集**です。訳語は専門家の確認を受けていません。
- 用語が決まったら `glossary.json` と `testset.json` を書き換え、`audio/` と `out/` を消して実行し直します。
- 自分で録音した声を使うときは、16bitのWAVを `audio/ja/t01.wav` のように置きます。すでにあるファイルは上書きしません。
- 合成音声は聞き取りやすいため、現場の声や騒音では結果が悪くなる可能性があります。方式を決める前に、実際の話者の録音でも試してください。
- `audio/` と `out/` はGitに入りません。実際の声を使う場合は、国内にあるPCで実行してください。Cloud Shellや国外のクラウドには置かないでください。

## テスト

```bash
python -m unittest    # Geminiには接続しない
```
