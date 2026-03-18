# RealtimeTranslator

※このプロジェクトは未完成です．より良いシステムにできそうな方いたら乗っかってくださると嬉しいです．Codexと一緒に探索した資産の共有目的でpublic公開にしました．

Apple Silicon Mac 向けのリアルタイム英語字幕化・日本語翻訳ツールです。Whisper をローカルで動かし、Keynote の発表者ツールと併用しやすいように、常時前面のフローティング字幕パネルを別ウィンドウで出せるようにしてあります。

UI は macOS ネイティブの SwiftUI で実装し、macOS 26 以降では `glassEffect` を使った Liquid Glass ベースの見た目になります。音声取り込みは Swift 側、文字起こしはローカル Python バックエンドまたは Groq Speech-to-Text、文脈付きの transcript 補正と翻訳は Groq で処理します。発表モードでは、読み込んだ論文PDFやスライドPDFをもとに回答案も生成できます。

GitHub Releases 向けには、Python バックエンドをスタンドアロン実行ファイルへ凍結し、それを同梱した `.app` と zip をワンタッチで生成できます。

## できること

- Mチップ Mac 上でローカル Whisper によるリアルタイム英語文字起こし
- 最近の履歴と学会メモを使った Groq による英語 transcript 補正
- 英語から日本語へのオフライン翻訳
- 長い発話を数秒単位で分割して順次字幕化
- `Transcript` モードでの翻訳なし逐次リアルタイム文字起こし
- `Online QA` モードでの Groq `whisper-large-v3-turbo` ベース完全オンライン音声認識
- Keynote 用の独立フローティング字幕パネル
- フローティングパネルを全 Space に表示し、フルスクリーン補助ウィンドウとして扱う設定
- 過去発話を小さい文字で追えるスクロール履歴
- 定期ローカルバックアップ
- `Audience` / `Presenter` / `Online QA` / `Transcript` モード切り替え
- `Presenter` / `Online QA` モードでの PDF ベース回答案生成
- 回答案は PDF から作った文脈ブリーフを使い、中学生レベルの表現で 2〜3 短文に整形
- オンライン時は Groq API で文脈付き transcript 補正と回答生成
- オフライン時は Argos Translate / Foundation Models にフォールバック

## 推奨環境

- Apple Silicon Mac
- macOS 15 以上
- macOS 26 以上なら Liquid Glass UI を有効化
- Xcode 26.2 以上
- Python 3.11 以上

## セットアップ

最初に Python バックエンドを準備します。

```bash
./scripts/setup_backend.sh
```

その後、アプリを起動します。

```bash
swift run RealtimeTranslator
```

Groq を使う場合は API キーを環境変数に入れて起動できます。

```bash
GROQ_API_KEY=your_key_here swift run RealtimeTranslator
```

初回の Whisper モデルロード時には Hugging Face からモデルを取得するため数分かかる場合があります。

## 使い方

1. アプリを起動して `Audience` / `Presenter` / `Online QA` / `Transcript` から用途に合うモードを選びます。
2. `Audience` / `Presenter` では `Whisper Model` を選び、`Online QA` では Groq Speech (`whisper-large-v3-turbo`) を使います。`Start` を押してマイク権限を許可します。
3. 必要なら `Show Panel` でフローティング字幕パネルを出します。
4. `Conference Overview` には学会全体の概要、分野、セッションテーマ、略語展開、専門用語、著者名を入れます。
5. `Current Talk Abstract` には現在進行中の発表のアブストや要点を入れます。
6. これらの変更はアプリ稼働中でも次のセグメントから即時反映されます。
7. Groq のモデルはテキスト入力ではなく一覧から選びます。API キーがあるときは Groq から実一覧を取得し、ないときは既定候補を出します。
8. 英語音声が入ると、`Audience` / `Presenter` ではローカル Whisper の生テキストを、`Online QA` では Groq Speech の生テキストを土台に、Groq が最近の履歴と上記2つの文脈を使って英語原文と日本語訳を補正します。
9. `Transcript` モードでは翻訳せず、Apple Speech の partial result を使って発話中の英語を単語レベルでフローティングパネルへ逐次表示します。
10. `Presenter` / `Online QA` モードでは `Load PDFs` から論文PDFやスライドPDFを読み込むと、本文 chunk と回答用の簡易ブリーフを先に準備し、質問終了時に英日回答案を自動生成します。

## Keynote 併用のポイント

- 字幕パネルは `NSWindow.CollectionBehavior.canJoinAllSpaces` と `fullScreenAuxiliary` を使っているので、Keynote の発表者画面と同時に表示しやすい構成です。
- 最も安定するのは、発表者ディスプレイ側にフローティング字幕パネルを置き、右上または右下に寄せる運用です。
- 会場マイクを拾う場合は Mac の入力デバイスを指向性マイクにしておくと精度が上がります。
- Zoom や Teams 越しの質疑なら、BlackHole などを既定入力にしてからアプリを起動すると運用しやすいです。

## アーキテクチャ

- `Sources/RealtimeTranslator`
  - SwiftUI UI
  - AVAudioEngine による音声入力
  - Keynote 用フローティングパネル
  - PDF 読み込み
  - バックアップ
  - Groq Speech-to-Text 連携
  - Groq / Foundation Models 回答生成
  - Groq による transcript 補正と文脈付き翻訳
  - バンドル済み standalone backend の優先起動
- `Sources/RealtimeTranslatorCore`
  - 発話区切りロジック
  - PDF チャンク化と簡易検索
- `Sources/RealtimeTranslator/Resources/Backend/transcriber.py`
  - `faster-whisper`
  - `Argos Translate`

## 開発コマンド

```bash
swift build
swift test
python3 -m py_compile Sources/RealtimeTranslator/Resources/Backend/transcriber.py
```

## 配布用ビルド

更新版を後から同じ手順で切れるように、配布用スクリプトを用意しています。

```bash
./scripts/build_backend_binary.sh
./scripts/build_macos_app.sh
./scripts/release_macos.sh
```

- `build_backend_binary.sh`
  - PyInstaller で Python バックエンドを `dist/RealtimeTranslatorBackend/` に凍結します。
- `build_macos_app.sh`
  - Swift Release ビルド、SwiftPM リソース、standalone backend をまとめて `dist/macos/RealtimeTranslator.app` を生成します。
- `release_macos.sh`
  - backend 凍結、`.app` 生成、zip 化まで一発で実行します。

必要に応じて以下を渡せます。

```bash
APP_VERSION=0.1.0 \
APP_BUILD_NUMBER=2026031601 \
APP_BUNDLE_IDENTIFIER=io.github.koseiyamamoto.realtimetranslator \
APPLE_DEVELOPER_IDENTITY="Developer ID Application: YOUR NAME (TEAMID)" \
APPLE_NOTARY_PROFILE=your-notary-profile \
./scripts/release_macos.sh
```

- `APPLE_DEVELOPER_IDENTITY` を渡すと Developer ID 署名します。
- `APPLE_NOTARY_PROFILE` も渡すと `notarytool` で notarize してから zip を作り直します。
- 何も渡さなければ ad-hoc 署名のローカル配布物を作ります。

公開前チェックは [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md) を参照してください。

## 注意

- オフライン翻訳モデル自動セットアップは `en -> ja` 固定です。
- Whisper は CPU の `int8` 実行です。Apple Silicon 上でも十分実用ですが、初回ロード時は重いです。
- 学会用としては `small.en`, `medium.en`, `distil-large-v3` が現実的です。精度重視なら `medium.en`、速度重視なら `small.en` が無難です。
- Groq API を使うには `GROQ_API_KEY` が必要です。
- Groq API キーはローカルの Keychain に保存し、その他の設定や文脈ノートはローカル snapshot に保存します。
- オンライン transcript 補正と回答生成の既定モデルは `llama-3.3-70b-versatile` です。
- `Online QA` モードの音声認識には Groq の `whisper-large-v3-turbo` を使います。必要なら `GROQ_SPEECH_MODEL` で上書きできます。
