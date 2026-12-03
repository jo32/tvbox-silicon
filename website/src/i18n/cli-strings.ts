// Copy for the "Yingxia CLI" section (after the FAQ), per site language.
import type { Lang } from "./strings";

export type CliOS = "unix" | "windows";

export interface CliStep {
  t: string;
  /** `code` in backticks is shown as code. */
  b: string;
  /** The command shown under the step. */
  cmd: string;
}

export interface CliCopy {
  /** The link to the section in the top bar. */
  nav: string;
  l1: string;
  l2: string;
  sub: string;
  steps: CliStep[];
  install: { t: string; b: string; os: Record<CliOS, string>; releases: string; guide: string };
  /** In the prompt, {skill} is the CLI skill's URL. */
  agent: { t: string; b: string; prompt: string };
}

const STEPS_CMD = ["yingxia init my-site", "yingxia run my-site home", "yingxia check my-site --device iphone", "yingxia serve my-site"];
const steps = (list: [string, string][]): CliStep[] => list.map(([t, b], i) => ({ t, b, cmd: STEPS_CMD[i] }));

export const CLI: Record<Lang, CliCopy> = {
  en: {
    nav: "CLI",
    l1: "Write your own sources.",
    l2: "Test them like the app.",
    sub: "The Yingxia CLI runs TVBox sources (JavaScript, Python, JAR and CatPaw) on the same runtimes as Yingxia, on macOS, Windows and Linux, and shows what will happen on iPhone and Apple TV before anyone installs them.",
    steps: steps([
      ["Start a source", "A folder with a `tvbox.json` and a starter spider that already passes every check. Add `--type py` for Python."],
      ["Run it", "Call one method and read the JSON it returns, with the spider's log."],
      ["Test it as on iPhone", "Home, category, details, play and the video itself, on the engines iPhone and Apple TV use."],
      ["Try it in the app", "Add the address it prints in Yingxia. Save a file and the app reloads it; its logs show up in your terminal."],
    ]),
    install: {
      t: "Install",
      b: "One download for macOS, Windows or Linux, with Node, Python, Java and QuickJS inside. Nothing else to set up.",
      os: { unix: "macOS & Linux", windows: "Windows" },
      releases: "Releases on GitHub",
      guide: "Full guide",
    },
    agent: {
      t: "Or ask an AI agent",
      b: "Agents can install the CLI and build a source with you. Copy this prompt:",
      prompt: "Read {skill} and follow it. Install the Yingxia CLI on this computer, then help me write a TVBox source and test it the way Yingxia runs it on iPhone.",
    },
  },
  ja: {
    nav: "CLI",
    l1: "ソースを自作して、",
    l2: "アプリと同じ環境でテスト。",
    sub: "映匣 CLI は、TVBox のソース（JavaScript、Python、JAR、CatPaw）を映匣と同じランタイムで実行します。macOS、Windows、Linux で動き、iPhone や Apple TV でどう動くかを公開前に確かめられます。",
    steps: steps([
      ["ソースを作る", "`tvbox.json` と、すべてのチェックに通るひな形のスパイダーが入ったフォルダを作ります。Python なら `--type py` を付けます。"],
      ["実行する", "メソッドを 1 つ呼び出して、返ってきた JSON とスパイダーのログを確認します。"],
      ["iPhone と同じ条件でテスト", "ホーム、カテゴリー、詳細、再生、そして動画まで、iPhone・Apple TV と同じエンジンで確かめます。"],
      ["アプリで試す", "表示されたアドレスを映匣に追加します。ファイルを保存するとアプリが読み込み直し、ログがターミナルに届きます。"],
    ]),
    install: {
      t: "インストール",
      b: "macOS、Windows、Linux それぞれダウンロードは 1 つだけ。Node、Python、Java、QuickJS が入っていて、ほかの準備はいりません。",
      os: { unix: "macOS・Linux", windows: "Windows" },
      releases: "GitHub のリリース",
      guide: "詳しいガイド",
    },
    agent: {
      t: "AI エージェントに任せる",
      b: "エージェントが CLI のインストールからソース作りまで手伝います。このプロンプトをコピーしてください。",
      prompt: "{skill} を読んで、その手順に従ってください。このコンピュータに映匣 CLI をインストールし、TVBox のソースを一緒に作って、映匣が iPhone で実行するのと同じ条件でテストしてください。",
    },
  },
  ko: {
    nav: "CLI",
    l1: "소스를 직접 만들고,",
    l2: "앱과 똑같이 테스트하세요.",
    sub: "Yingxia CLI는 TVBox 소스(JavaScript, Python, JAR, CatPaw)를 Yingxia와 같은 런타임으로 실행합니다. macOS, Windows, Linux에서 동작하며, iPhone과 Apple TV에서 어떻게 될지 배포 전에 확인할 수 있습니다.",
    steps: steps([
      ["소스 시작하기", "`tvbox.json`과 모든 검사를 통과하는 기본 스파이더가 든 폴더를 만듭니다. Python은 `--type py`를 붙이세요."],
      ["실행하기", "메서드 하나를 호출하고, 돌아온 JSON과 스파이더 로그를 확인합니다."],
      ["iPhone처럼 테스트", "홈, 카테고리, 상세, 재생, 그리고 영상까지 iPhone·Apple TV와 같은 엔진으로 확인합니다."],
      ["앱에서 써 보기", "출력된 주소를 Yingxia에 추가하세요. 파일을 저장하면 앱이 다시 불러오고, 로그가 터미널에 표시됩니다."],
    ]),
    install: {
      t: "설치",
      b: "macOS, Windows, Linux마다 다운로드 하나. Node, Python, Java, QuickJS가 들어 있어 따로 준비할 것이 없습니다.",
      os: { unix: "macOS·Linux", windows: "Windows" },
      releases: "GitHub 릴리스",
      guide: "자세한 안내",
    },
    agent: {
      t: "AI 에이전트에게 맡기기",
      b: "에이전트가 CLI 설치부터 소스 만들기까지 함께합니다. 이 프롬프트를 복사하세요.",
      prompt: "{skill}을 읽고 그대로 따라 주세요. 이 컴퓨터에 Yingxia CLI를 설치한 뒤, TVBox 소스를 함께 만들고 Yingxia가 iPhone에서 실행하는 방식으로 테스트해 주세요.",
    },
  },
  "zh-Hant": {
    nav: "CLI",
    l1: "自己寫片源，",
    l2: "照 App 的方式測試。",
    sub: "映匣 CLI 用和映匣相同的執行環境執行 TVBox 片源（JavaScript、Python、JAR、CatPaw），支援 macOS、Windows 和 Linux，發布之前就能知道片源在 iPhone 和 Apple TV 上會怎樣。",
    steps: steps([
      ["建立片源", "產生一個資料夾，內有 `tvbox.json` 和一個已通過所有檢查的範例爬蟲。Python 請加上 `--type py`。"],
      ["執行", "呼叫一個方法，查看它回傳的 JSON 和爬蟲的日誌。"],
      ["用 iPhone 的方式測試", "首頁、分類、詳情、播放，一直到影片本身，都用和 iPhone、Apple TV 相同的引擎檢查。"],
      ["在 App 裡試用", "把它顯示的網址加到映匣。儲存檔案後 App 會重新載入，日誌會出現在終端機裡。"],
    ]),
    install: {
      t: "安裝",
      b: "macOS、Windows、Linux 各一個下載檔，內含 Node、Python、Java 和 QuickJS，不用另外準備任何東西。",
      os: { unix: "macOS、Linux", windows: "Windows" },
      releases: "GitHub 上的版本",
      guide: "完整說明",
    },
    agent: {
      t: "或交給 AI 代理",
      b: "代理可以幫你安裝 CLI，並和你一起寫片源。複製這段提示：",
      prompt: "請閱讀 {skill} 並照著做：在這台電腦上安裝映匣 CLI，然後幫我寫一個 TVBox 片源，並用映匣在 iPhone 上執行的方式測試它。",
    },
  },
};
