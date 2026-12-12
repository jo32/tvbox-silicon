// Copy for the "How to install" section, per site language.
import type { Lang } from "./strings";

export type Platform = "mac" | "ios" | "tv";
export type Sideload = Exclude<Platform, "mac">;
export type Mode = "testflight" | "agent" | "cli" | "app";

export interface Step {
  t: string;
  b: string;
}

export interface InstallCopy {
  nav: string;
  l1: string;
  l2: string;
  sub: string;
  device: Record<Platform, string>;
  req: Record<Platform, string>;
  tag: Record<Platform, string>;
  dl: Record<Platform, string>;
  /** Product-style title per platform, e.g. "Yingxia for Mac". */
  title: Record<Platform, string>;
  /** Short download button label. */
  get: string;
  /** The link to the Intel Mac package, beside the Mac Download button (which is Apple silicon). */
  intel: string;
  /** Heading above the steps. */
  how: string;
  steps: Record<Platform, Step[]>;
  /** The Terminal card: title, intro, the comment above each command, and the Windows note. */
  cli: { t: string; b: string; install: string; login: string; pair: string; pairTv: string; sign: string; win: string };
  /** The AI agent card. In the prompts, {skill} is the install skill's URL and {ipa} the download. */
  agent: { t: string; b: string; works: string; web: string; prompt: Record<Sideload, string> };
  copy: string;
  copied: string;
  /** The install-mode switcher; TestFlight is the recommended mode. */
  modes: { label: string; rec: string } & Record<Mode, string>;
  /** Shown when choosing AI agent copies the prompt. */
  copiedPrompt: string;
  /** Steps for the AI agent and App modes (the Terminal mode uses `steps`). */
  agentSteps: Record<Sideload, Step[]>;
  appSteps: Record<Sideload, Step[]>;
  /** The App mode's card: each app's platforms. */
  apps: { t: string; b: string; impactor: string; iloader: string; sideloadly: string };
  keep: { t: string; b: string; free: string; freeTime: string; paid: string; paidTime: string; tip: string };
  guide: string;
  /** TestFlight, the recommended install for iPhone, iPad and Apple TV: its eyebrow, button, the caption under
   * the QR code (`t`; `here` stands in for the code on an iPhone or iPad), steps and keep-up-to-date panel. */
  tf: {
    tag: string;
    join: string;
    t: string;
    here: Record<Sideload, string>;
    open: string;
    app: string;
    steps: Record<Sideload, Step[]>;
    keep: { t: string; b: string; days: string; daysLabel: string; devices: string; devicesLabel: string };
    /** iPhone and iPad: Yingxia Pro, a lifetime code sold on ifdian (爱发电) and for Telegram Stars in the bot. */
    pro: { tag: string; t: string; b: string; cta: string; life: string; lifeLabel: string; wait: string; waitLabel: string; ifdian: string; pay: string; stars: string; after: string };
    /** iPhone and iPad: Claim Pro with an ifdian order number, no Telegram (yingxia-accounts src/proweb.ts), then the
     * Yingxia Pro invitation to any address that gets mail (no emailed code: the order proves it). Placeholders: {n}, {email},
     * {date}. `err` keys are the API's errors that `claim.err` doesn't cover. */
    proClaim: {
      t: string; b: string; order: string; go: string; again: string; ok: string; next: string; hint: string; gifts: string;
      check: string; checkB: string; send: string; edit: string; done: string; doneB: string; invited: string; changeFrom: string; noPro: string;
      err: Record<"order" | "closed" | "not_found" | "unpaid" | "other_item" | "unreachable" | "telegram" | "disposable" | "no_mail" | "current" | "too_soon" | "taken" | "not_sent", string>;
    };
    /** iPhone and iPad: the public link is full, so Yingxia Beta's daily places are claimed on the page.
     * `ask` is the button under the title. */
    slots: { left: string; full: string; bot: string; ask: string };
    /** The claim card: hold a place for 10 minutes, confirm an address with an emailed code. Placeholders: {time},
     * {email}, {n} (tries left), {date}. `units` are hours and minutes for {time}. `err` keys are the API's errors. */
    claim: {
      get: string; held: string; email: string; hint: string; send: string; cancel: string; sent: string; code: string;
      confirm: string; resend: string; other: string; done: string; doneB: string; expired: string; opensIn: string;
      units: [string, string]; bot: string; pro: string;
      err: Record<"invalid" | "domain" | "invited" | "removed" | "wait" | "too_many" | "wrong" | "no_code" | "busy" | "limit" | "full" | "mail_failed" | "apple" | "slow_down" | "other", string>;
    };
  };
}

export const INSTALL: Record<Lang, InstallCopy> = {
  en: {
    nav: "Install",
    l1: "Get Yingxia",
    l2: "on every screen.",
    sub: "The Mac app is a signed download. The iPhone, iPad and Apple TV apps are in public beta on TestFlight, Apple's own app for betas: no computer, cable or re-signing needed. You can still sideload the IPA with cider, or hand the job to your AI agent.",
    device: { mac: "Mac", ios: "iPhone & iPad", tv: "Apple TV" },
    req: { mac: "macOS 15+ · Apple silicon or Intel", ios: "iOS & iPadOS 17+", tv: "tvOS 17+" },
    tag: { mac: "Signed & notarized", ios: "Preview · Sideload", tv: "Preview · Sideload" },
    dl: { mac: "Download for Mac", ios: "Download the iPhone & iPad IPA", tv: "Download the Apple TV IPA" },
    title: { mac: "Yingxia for Mac", ios: "Yingxia for iPhone and iPad", tv: "Yingxia for Apple TV" },
    get: "Download",
    intel: "Download for Intel Mac",
    how: "Install in a few steps.",
    steps: {
      mac: [
        { t: "Download", b: "Get the disk image. It's signed and notarized by Apple." },
        { t: "Drag to Applications", b: "Open the DMG and drag Yingxia into your Applications folder." },
        { t: "Open and subscribe", b: "Launch Yingxia and paste your TVBox subscription URL." },
      ],
      ios: [
        { t: "Get the IPA and cider", b: "Download the iPhone & iPad IPA, then install cider, a free sideloading tool for macOS, Windows and Linux." },
        { t: "Sign in", b: "Run cider account login with your Apple account. A free account works, and you type the password yourself." },
        { t: "Plug in and trust", b: "Connect with a USB cable, unlock the device, tap Trust, then run cider device trust." },
        { t: "Sign and install", b: "cider signs the IPA with your account and installs it in one go." },
        { t: "Trust and play", b: "On the device, trust your Apple account in Settings → General → VPN & Device Management, turn on Developer Mode if asked, and open Yingxia." },
      ],
      tv: [
        { t: "Get the IPA and cider", b: "Download the Apple TV IPA and install cider on a Mac on the same network as your Apple TV. Apple TV installs need a Mac." },
        { t: "Sign in", b: "Run cider account login with your Apple account. A free account works, and you type the password yourself." },
        { t: "Pair once with Xcode", b: "On Apple TV, open Settings → Remotes and Devices → Remote App and Devices. On the Mac, open Xcode → Window → Devices and Simulators, select the Apple TV, click Pair and type the PIN." },
        { t: "Sign and install", b: "cider signs the IPA and sends it over Wi-Fi. The first install takes a few minutes." },
        { t: "Press play", b: "Open Yingxia on your Apple TV and add your subscription." },
      ],
    },
    cli: { t: "Run it yourself", b: "In Terminal, from the folder with the IPA:", install: "Install cider (macOS, Homebrew)", login: "Sign in to your Apple account", pair: "Pair your device", sign: "Sign and install", pairTv: "Pair Apple TV once in Xcode › Devices and Simulators, then check it's listed", win: "On Windows, download cider.exe from its releases and install iTunes or Apple Devices; the other commands are the same." },
    agent: {
      t: "Let your AI agent do it",
      b: "Paste this into an agent that can run commands on your computer. It reads Yingxia's install guide for agents and runs cider for you.",
      works: "Works with",
      web: "Web chats can't run the install. Use the agent's desktop or terminal app.",
      prompt: {
        ios: "Install Yingxia on my iPhone or iPad. First read {skill} and follow it. Use cider to sign the latest iOS IPA ({ipa}) with my Apple account and install it. Let me type my own password, and ask me before anything that could revoke a certificate.",
        tv: "Install Yingxia on my Apple TV from this Mac. First read {skill} and follow it. Use cider to sign the latest Apple TV IPA ({ipa}) with my Apple account and install it over Wi-Fi. Let me type my own password, and ask me before anything that could revoke a certificate.",
      },
    },
    copy: "Copy",
    copied: "Copied",
    modes: { label: "How to install", rec: "Recommended", testflight: "TestFlight", agent: "AI agent", cli: "Terminal", app: "App" },
    copiedPrompt: "Prompt copied. Paste it into your agent.",
    agentSteps: {
      ios: [
        { t: "Copy the prompt", b: "Choosing AI agent copies it for you. It points your agent at Yingxia's install guide for agents." },
        { t: "Paste it into your agent", b: "Any agent that can run commands on your Mac, Windows or Linux computer, such as Claude Code, WorkBuddy, Doubao, Grok Build, Gemini CLI or Codex. It downloads the IPA and sets up cider." },
        { t: "Plug in and sign in", b: "Connect the device by USB and tap Trust. When cider asks, type your Apple account password yourself." },
        { t: "Trust and play", b: "On the device, trust your Apple account in Settings → General → VPN & Device Management, turn on Developer Mode if asked, and open Yingxia." },
      ],
      tv: [
        { t: "Copy the prompt", b: "Choosing AI agent copies it for you. It points your agent at Yingxia's install guide for agents." },
        { t: "Paste it into your agent", b: "Use an agent on a Mac on the same network as your Apple TV; Apple TV installs need a Mac. It downloads the IPA and sets up cider." },
        { t: "Pair and sign in", b: "On Apple TV, open Settings → Remotes and Devices → Remote App and Devices; the first time, pair it in Xcode on the Mac with the PIN the TV shows. Type your Apple account password into cider yourself." },
        { t: "Press play", b: "The first install takes a few minutes over Wi-Fi. Then open Yingxia on your Apple TV." },
      ],
    },
    appSteps: {
      ios: [
        { t: "Download the IPA", b: "Get the iPhone & iPad IPA above." },
        { t: "Get a sideloading app", b: "Impactor, iloader or Sideloadly, all free. Links below." },
        { t: "Sign in and add the IPA", b: "Connect the device by USB and tap Trust, sign in with your Apple account, add the IPA and start the install." },
        { t: "Trust and play", b: "On the device, trust your Apple account in Settings → General → VPN & Device Management, turn on Developer Mode if asked, and open Yingxia." },
      ],
      tv: [
        { t: "Download the IPA", b: "Get the Apple TV IPA above." },
        { t: "Get a sideloading app", b: "Impactor, or Sideloadly on a Mac. iloader doesn't support Apple TV." },
        { t: "Pair and install", b: "Keep Remote App and Devices open on Apple TV, pair with the PIN, sign in with your Apple account and add the IPA." },
        { t: "Press play", b: "Open Yingxia on your Apple TV." },
      ],
    },
    apps: { t: "Sideloading apps", b: "Free apps that sign the IPA with your Apple account. Download them only from these official links.", impactor: "macOS, Windows, Linux · iPhone, iPad, Apple TV", iloader: "macOS, Windows, Linux · iPhone, iPad", sideloadly: "macOS, Windows · Apple TV from a Mac" },
    keep: {
      t: "Keep it signed",
      b: "Sideloaded apps stop opening when their signature expires. Renew it before then: run cider refresh run if you signed with --refresh, or use your sideloading app's refresh.",
      free: "Free Apple account",
      freeTime: "7 days",
      paid: "Apple Developer Program",
      paidTime: "1 year",
      tip: "Reinstall with the same Apple account to keep your favorites and history.",
    },
    guide: "Full guide and troubleshooting",
    tf: {
      tag: "Public beta · TestFlight",
      join: "Join the beta",
      t: "Scan to join the beta",
      here: { ios: "If TestFlight isn't on this device yet, get it from the App Store first, then get an invitation here.", tv: "If this device uses the same Apple Account as your Apple TV, open the invite here and tap Accept in TestFlight, then install on the TV." },
      open: "Open the invite",
      app: "Get TestFlight",
      steps: {
        ios: [
          { t: "Get TestFlight", b: "Install TestFlight, Apple's free app for beta apps, from the App Store on your iPhone or iPad." },
          { t: "Get an invitation", b: "Tap Get an invitation to hold one of today's places for 10 minutes, enter a supported email address, then the 6-digit code we email you. 100 places open every day at 20:00 (UTC+8)." },
          { t: "Accept and install", b: "Apple emails you an invitation to Yingxia Beta. Open it on your iPhone or iPad, tap Accept in TestFlight, then Install." },
        ],
        tv: [
          { t: "Get TestFlight on both", b: "Install TestFlight from the App Store on your Apple TV and on an iPhone or iPad. Both need the same Apple Account. TestFlight on Apple TV needs tvOS 18 or later." },
          { t: "Accept on your iPhone", b: "Scan the code, or open the invite on the iPhone or iPad, and tap Accept in TestFlight." },
          { t: "Install on Apple TV", b: "Open TestFlight on Apple TV, choose Yingxia for Apple TV and select Install." },
        ],
      },
      keep: { t: "Updates come to you", b: "TestFlight tells you when a new build is out. Turn on Automatic Updates and it installs the new build for you, well before the old one expires.", days: "90 days", daysLabel: "Each beta build", devices: "30", devicesLabel: "Devices per Apple Account" },
      pro: {
        tag: "Yingxia Pro",
        t: "Skip the daily wait with Pro.",
        cta: "Skip the wait with Pro",
        b: "Yingxia Pro is a lifetime redeem code. Pro members can join Yingxia Pro, their own TestFlight app, at any time: no daily places, no waiting for 20:00. Each code works once, so you can also give one as a gift.",
        life: "Lifetime",
        lifeLabel: "One payment, no renewals",
        wait: "No wait",
        waitLabel: "Your own TestFlight app",
        ifdian: "Buy on ifdian",
        pay: "WeChat Pay or Alipay",
        stars: "Pay with Telegram Stars",
        after: "Paid with Telegram Stars? The bot sends your code: send /redeem with it, then /pro with a supported email address.",
      },
      proClaim: {
        t: "Bought on ifdian? Claim it here.",
        b: "Enter your ifdian order number (订单号, in ifdian › My orders). No Telegram needed: you get Pro and your Yingxia Pro invitation right here.",
        order: "ifdian order number",
        go: "Claim Pro",
        again: "Use another order number",
        ok: "Pro is yours",
        next: "Now get your invitation to Yingxia Pro on TestFlight.",
        hint: "Any address you read: Apple emails the TestFlight invitation there.",
        gifts: "Codes to give away ({n}). Each works once, in the app (Settings › Account) or with /redeem in @yingxia_sup_bot:",
        check: "Send the invitation to this address?",
        checkB: "Check the spelling. You can change the address only once every 90 days.",
        send: "Send invitation",
        edit: "Edit",
        done: "Invitation on its way",
        doneB: "Apple will email a TestFlight invitation to Yingxia Pro to {email}. Open it on your iPhone or iPad and tap Accept.",
        invited: "Your Yingxia Pro invitation went to {email}. Look for Apple's email there (check spam too), or open TestFlight on that Apple Account.",
        changeFrom: "You can change the address from {date}.",
        noPro: "This order doesn't have Pro any more. If that's wrong, ask in the Yingxia Telegram group.",
        err: {
          order: "That isn't an order number. It's the long number in ifdian › My orders.",
          closed: "Claiming isn't open right now. Try again later.",
          not_found: "There's no Yingxia order with this number. Check it in ifdian › My orders.",
          unpaid: "This order isn't paid yet.",
          other_item: "This order isn't for Yingxia Pro.",
          unreachable: "ifdian can't be reached right now. Try again in a few minutes.",
          telegram: "This order was claimed in the Telegram bot, and your code is there. Send /paysupport to @yingxia_sup_bot to see it, and /pro for the invitation.",
          disposable: "Use an address you keep: throwaway mail services aren't accepted.",
          no_mail: "This address can't get mail. Check the part after @.",
          current: "This is already your Yingxia Pro address. Look for Apple's email there (check spam too).",
          too_soon: "Your Yingxia Pro address can change once every 90 days: from {date}.",
          taken: "This address is already used by another Pro member.",
          not_sent: "Apple didn't take the invitation just now. Try again in a minute.",
        },
      },
      slots: { left: "places left today", full: "Today's places are taken. New ones open at 20:00 (UTC+8).", bot: "Open the bot", ask: "Get an invitation" },
      claim: {
        get: "Get an invitation",
        held: "Place held for you",
        email: "Your email address",
        hint: "iCloud, me.com, mac.com, Gmail, Yahoo, QQ Mail, Foxmail, 163 Mail, outlook.com, live.com, hotmail.com, msn.com, 139.com, and Proton Mail. We'll email you a 6-digit code to check it's yours.",
        send: "Send code",
        cancel: "Give the place back",
        sent: "We emailed a 6-digit code to",
        code: "6-digit code from the email",
        confirm: "Confirm",
        resend: "Send again",
        other: "Use another address",
        done: "Invitation on its way",
        doneB: "Apple will email a TestFlight invitation to Yingxia Beta to {email}. Open it on your iPhone or iPad and tap Accept.",
        expired: "Your 10 minutes ran out, so the place went back. You can try again.",
        opensIn: "New places open at 20:00 (UTC+8), in {time}.",
        units: [" h", " min"],
        bot: "Ask the Telegram bot instead",
        pro: "Pro members: send /pro to the bot for Yingxia Pro, no place needed.",
        err: {
          invalid: "That isn't an email address.",
          domain: "Use an address from iCloud, me.com, mac.com, Gmail, Yahoo, QQ Mail, Foxmail, 163 Mail, outlook.com, live.com, hotmail.com, msn.com, 139.com, or Proton Mail.",
          invited: "This address already has an invitation to Yingxia Beta. Look for Apple's email there (check spam too), or open TestFlight.",
          removed: "This address was removed for not using Yingxia Beta for 7 days. It can ask again from {date}.",
          wait: "A code was just sent. Wait a minute before asking again.",
          too_many: "Too many codes for this address today. Try again tomorrow.",
          wrong: "That code isn't right. {n} tries left.",
          no_code: "That code has run out. Send a new one.",
          busy: "Too many places are held from your network right now. Try again in a few minutes.",
          limit: "Too many tries from your network today. Try again tomorrow, or ask the Telegram bot.",
          full: "Today's places just ran out.",
          mail_failed: "The email couldn't be sent. Check the address.",
          apple: "Apple didn't take the invitation just now. Press Confirm again in a minute.",
          slow_down: "That was a lot of tries. Wait a minute.",
          other: "Something went wrong. Try again in a moment.",
        },
      },
    },
  },
  ja: {
    nav: "インストール",
    l1: "どの画面にも、",
    l2: "映匣を。",
    sub: "Mac 版は署名済みアプリとしてダウンロードできます。iPhone、iPad、Apple TV 版は Apple 公式のベータ版配信アプリ TestFlight でパブリックベータを公開中です。パソコンもケーブルも再署名も要りません。cider で IPA をサイドロードしたり、AI エージェントに任せたりすることもできます。",
    device: { mac: "Mac", ios: "iPhone・iPad", tv: "Apple TV" },
    req: { mac: "macOS 15 以降 · Apple シリコンまたは Intel", ios: "iOS・iPadOS 17 以降", tv: "tvOS 17 以降" },
    tag: { mac: "署名・公証済み", ios: "プレビュー · サイドロード", tv: "プレビュー · サイドロード" },
    dl: { mac: "Mac 版をダウンロード", ios: "iPhone・iPad 用 IPA をダウンロード", tv: "Apple TV 用 IPA をダウンロード" },
    title: { mac: "Mac 版 映匣", ios: "iPhone・iPad 版 映匣", tv: "Apple TV 版 映匣" },
    get: "ダウンロード",
    intel: "Intel 搭載 Mac 用をダウンロード",
    how: "数ステップでインストール。",
    steps: {
      mac: [
        { t: "ダウンロード", b: "Apple による署名・公証済みのディスクイメージを入手します。" },
        { t: "アプリケーションへ", b: "DMG を開き、映匣を「アプリケーション」フォルダにドラッグします。" },
        { t: "開いて登録", b: "映匣を起動し、TVBox のサブスクリプション URL を貼り付けます。" },
      ],
      ios: [
        { t: "IPA と cider を入手", b: "iPhone・iPad 用 IPA をダウンロードし、macOS・Windows・Linux 用の無料サイドロードツール cider をインストールします。" },
        { t: "サインイン", b: "cider account login を実行し、Apple アカウントでサインインします。無料アカウントで構いません。パスワードはご自身で入力します。" },
        { t: "接続して信頼", b: "USB ケーブルで接続し、ロックを解除して「信頼」をタップしてから cider device trust を実行します。" },
        { t: "署名してインストール", b: "cider があなたのアカウントで IPA に署名し、そのままインストールします。" },
        { t: "信頼して再生", b: "デバイスの「設定」→「一般」→「VPN とデバイス管理」で自分の Apple アカウントを信頼し、求められたらデベロッパモードをオンにして映匣を開きます。" },
      ],
      tv: [
        { t: "IPA と cider を入手", b: "Apple TV 用 IPA をダウンロードし、Apple TV と同じネットワークにある Mac に cider をインストールします。Apple TV へのインストールには Mac が必要です。" },
        { t: "サインイン", b: "cider account login を実行し、Apple アカウントでサインインします。無料アカウントで構いません。パスワードはご自身で入力します。" },
        { t: "Xcode で一度ペアリング", b: "Apple TV で「設定」→「リモコンとデバイス」→「Remote App とデバイス」を開きます。Mac で Xcode の「Window」→「Devices and Simulators」を開き、Apple TV を選んで「Pair」をクリックし、PIN を入力します。" },
        { t: "署名してインストール", b: "cider が IPA に署名し、Wi-Fi 経由で送ります。初回のインストールには数分かかります。" },
        { t: "再生しよう", b: "Apple TV で映匣を開き、サブスクリプションを追加します。" },
      ],
    },
    cli: { t: "自分で実行する", b: "IPA のあるフォルダでターミナルを開いて：", install: "cider をインストール（macOS・Homebrew）", login: "Apple アカウントにサインイン", pair: "デバイスをペアリング", sign: "署名してインストール", pairTv: "Apple TV は先に Xcode の「Devices and Simulators」で一度ペアリングし、表示を確認", win: "Windows では cider.exe をリリースページからダウンロードし、iTunes か Apple Devices をインストールしてください。ほかのコマンドは同じです。" },
    agent: {
      t: "AI エージェントに任せる",
      b: "お使いのコンピュータでコマンドを実行できるエージェントに貼り付けてください。映匣のエージェント向けインストールガイドを読み、cider を実行してくれます。",
      works: "対応エージェント",
      web: "Web 版のチャットではインストールできません。エージェントのデスクトップ版かターミナル版を使ってください。",
      prompt: {
        ios: "iPhone か iPad に映匣をインストールしてください。まず {skill} を読み、その手順に従ってください。cider で最新の iOS 用 IPA（{ipa}）を私の Apple アカウントで署名してインストールしてください。パスワードは私が自分で入力します。証明書を失効させる可能性がある操作の前には必ず確認してください。",
        tv: "この Mac から Apple TV に映匣をインストールしてください。まず {skill} を読み、その手順に従ってください。cider で最新の Apple TV 用 IPA（{ipa}）を私の Apple アカウントで署名し、Wi-Fi 経由でインストールしてください。パスワードは私が自分で入力します。証明書を失効させる可能性がある操作の前には必ず確認してください。",
      },
    },
    copy: "コピー",
    copied: "コピーしました",
    modes: { label: "インストール方法", rec: "おすすめ", testflight: "TestFlight", agent: "AI エージェント", cli: "ターミナル", app: "アプリ" },
    copiedPrompt: "プロンプトをコピーしました。エージェントに貼り付けてください。",
    agentSteps: {
      ios: [
        { t: "プロンプトをコピー", b: "「AI エージェント」を選ぶと自動でコピーされます。エージェント向けの映匣インストールガイドを読ませるプロンプトです。" },
        { t: "エージェントに貼り付け", b: "Mac、Windows、Linux でコマンドを実行できるエージェント（Claude Code、WorkBuddy、豆包、Grok Build、Gemini CLI、Codex など）に貼り付けます。IPA のダウンロードと cider の準備はエージェントが行います。" },
        { t: "接続してサインイン", b: "USB でデバイスを接続して「信頼」をタップします。cider に聞かれたら、Apple アカウントのパスワードはご自身で入力します。" },
        { t: "信頼して再生", b: "デバイスの「設定」→「一般」→「VPN とデバイス管理」で自分の Apple アカウントを信頼し、求められたらデベロッパモードをオンにして映匣を開きます。" },
      ],
      tv: [
        { t: "プロンプトをコピー", b: "「AI エージェント」を選ぶと自動でコピーされます。エージェント向けの映匣インストールガイドを読ませるプロンプトです。" },
        { t: "エージェントに貼り付け", b: "Apple TV と同じネットワークにある Mac のエージェントを使います（Apple TV へのインストールには Mac が必要です）。IPA のダウンロードと cider の準備はエージェントが行います。" },
        { t: "ペアリングしてサインイン", b: "Apple TV で「設定」→「リモコンとデバイス」→「Remote App とデバイス」を開きます。初回は Mac の Xcode で、TV に表示された PIN を使ってペアリングします。Apple アカウントのパスワードはご自身で cider に入力します。" },
        { t: "再生しよう", b: "初回は Wi-Fi 経由で数分かかります。その後 Apple TV で映匣を開きます。" },
      ],
    },
    appSteps: {
      ios: [
        { t: "IPA をダウンロード", b: "上のボタンから iPhone・iPad 用 IPA を入手します。" },
        { t: "サイドロードアプリを入手", b: "Impactor、iloader、Sideloadly のいずれか（すべて無料）。リンクは下にあります。" },
        { t: "サインインして IPA を追加", b: "USB で接続して「信頼」をタップし、Apple アカウントでサインインして IPA を追加し、インストールを開始します。" },
        { t: "信頼して再生", b: "デバイスの「設定」→「一般」→「VPN とデバイス管理」で自分の Apple アカウントを信頼し、求められたらデベロッパモードをオンにして映匣を開きます。" },
      ],
      tv: [
        { t: "IPA をダウンロード", b: "上のボタンから Apple TV 用 IPA を入手します。" },
        { t: "サイドロードアプリを入手", b: "Impactor、または Mac 版 Sideloadly。iloader は Apple TV に対応していません。" },
        { t: "ペアリングしてインストール", b: "Apple TV で「Remote App とデバイス」を開いたまま PIN でペアリングし、Apple アカウントでサインインして IPA を追加します。" },
        { t: "再生しよう", b: "Apple TV で映匣を開きます。" },
      ],
    },
    apps: { t: "サイドロードアプリ", b: "あなたの Apple アカウントで IPA に署名する無料アプリです。必ず以下の公式リンクからダウンロードしてください。", impactor: "macOS・Windows・Linux · iPhone、iPad、Apple TV", iloader: "macOS・Windows・Linux · iPhone、iPad", sideloadly: "macOS・Windows · Apple TV は Mac から" },
    keep: {
      t: "署名を保つ",
      b: "サイドロードしたアプリは署名の期限が切れると起動しなくなります。期限前に更新しましょう。--refresh 付きで署名した場合は cider refresh run、アプリで入れた場合はそのアプリの更新機能を使います。",
      free: "無料の Apple アカウント",
      freeTime: "7 日間",
      paid: "Apple Developer Program",
      paidTime: "1 年間",
      tip: "同じ Apple アカウントで再インストールすれば、お気に入りや履歴はそのまま残ります。",
    },
    guide: "詳しい手順とトラブルシューティング",
    tf: {
      tag: "パブリックベータ · TestFlight",
      join: "ベータに参加",
      t: "スキャンしてベータに参加",
      here: { ios: "TestFlight がまだなければ、先に App Store から入手してから、ここで招待を受け取ってください。", tv: "このデバイスが Apple TV と同じ Apple アカウントなら、ここで招待を開いて TestFlight で承認し、テレビでインストールします。" },
      open: "招待を開く",
      app: "TestFlight を入手",
      steps: {
        ios: [
          { t: "TestFlight を入手", b: "iPhone または iPad の App Store から、Apple の無料ベータ版アプリ TestFlight をインストールします。" },
          { t: "招待を受け取る", b: "「招待を受け取る」で今日の枠を 10 分間確保し、対応しているメールアドレスと、メールで届く 6 桁のコードを入力します。毎日 20:00（UTC+8）に 100 枠が開きます。" },
          { t: "承認してインストール", b: "Apple から Yingxia Beta への招待メールが届きます。iPhone または iPad で開き、TestFlight で「承認」、続いて「インストール」をタップします。" },
        ],
        tv: [
          { t: "両方に TestFlight を入手", b: "Apple TV と iPhone または iPad に、App Store から TestFlight をインストールします。どちらも同じ Apple アカウントが必要です。Apple TV の TestFlight には tvOS 18 以降が必要です。" },
          { t: "iPhone で承認", b: "コードを読み取るか、iPhone・iPad で招待を開き、TestFlight で「承認」をタップします。" },
          { t: "Apple TV でインストール", b: "Apple TV で TestFlight を開き、Yingxia for Apple TV を選んで「インストール」を選択します。" },
        ],
      },
      keep: { t: "アップデートは自動で", b: "新しいビルドが出ると TestFlight が知らせてくれます。自動アップデートをオンにすれば、古いビルドの期限が切れる前に新しいビルドが自動でインストールされます。", days: "90 日", daysLabel: "各ベータビルドの有効期間", devices: "30", devicesLabel: "Apple アカウントあたりのデバイス数" },
      pro: {
        tag: "Yingxia Pro",
        t: "Pro なら待たずに。",
        cta: "Pro なら待たずに",
        b: "Yingxia Pro は買い切りの引き換えコードです。Pro 会員は専用の TestFlight アプリ「Yingxia Pro」にいつでも参加でき、毎日の枠も 20:00 を待つ必要もありません。コードは 1 回限りなので、プレゼントにもできます。",
        life: "買い切り",
        lifeLabel: "一度の支払い、更新なし",
        wait: "待たずに",
        waitLabel: "専用の TestFlight アプリ",
        ifdian: "愛発電（ifdian）で購入",
        pay: "WeChat Pay・Alipay",
        stars: "Telegram Stars で支払う",
        after: "Telegram Stars で支払った場合は、ボットからコードが届きます。/redeem とコード、続けて /pro と対応しているメールアドレスを送ってください。",
      },
      proClaim: {
        t: "愛発電で購入した方は、ここで受け取れます。",
        b: "愛発電の注文番号（愛発電の「マイ注文」にある長い数字）を入力してください。Telegram は不要です。ここで Pro が有効になり、Yingxia Pro の招待も受け取れます。",
        order: "愛発電の注文番号",
        go: "Pro を受け取る",
        again: "別の注文番号にする",
        ok: "Pro が有効になりました",
        next: "次に、Yingxia Pro の TestFlight 招待を受け取りましょう。",
        hint: "普段使っているアドレスを入力してください。Apple から TestFlight の招待メールが届きます。",
        gifts: "この注文には、ほかに {n} 個の Pro コードがあります。プレゼントにどうぞ。各コードは 1 回限りで、アプリの「設定 › アカウント」か、@yingxia_sup_bot に /redeem を送って使えます：",
        check: "このアドレスに招待を送りますか？",
        checkB: "つづりを確認してください。アドレスの変更は 90 日に 1 回だけです。",
        send: "招待を送る",
        edit: "修正する",
        done: "招待を送りました",
        doneB: "Apple から {email} に Yingxia Pro の TestFlight 招待メールが届きます。iPhone か iPad で開いて「承認」をタップしてください。",
        invited: "Yingxia Pro の招待は {email} に送りました。そのアドレスで Apple からのメールを探すか（迷惑メールも確認してください）、その Apple アカウントの TestFlight を開いてください。",
        changeFrom: "{date} からアドレスを変更できます。",
        noPro: "この注文の Pro はもう有効ではありません。心当たりがない場合は、Yingxia の Telegram グループで聞いてください。",
        err: {
          order: "注文番号ではありません。愛発電の「マイ注文」にある長い数字です。",
          closed: "現在は受け取れません。しばらくしてからもう一度お試しください。",
          not_found: "この番号の Yingxia の注文が見つかりません。愛発電の「マイ注文」で確認してください。",
          unpaid: "この注文はまだ支払いが完了していません。",
          other_item: "この注文は Yingxia Pro のものではありません。",
          unreachable: "愛発電に接続できません。数分後にもう一度お試しください。",
          telegram: "この注文は Telegram ボットで受け取り済みで、コードはそちらにあります。@yingxia_sup_bot に /paysupport を送ると確認でき、/pro で招待を受け取れます。",
          disposable: "使い捨てメールは使えません。普段使っているアドレスを入力してください。",
          no_mail: "このアドレスはメールを受け取れません。@ 以降を確認してください。",
          current: "このアドレスはすでに Yingxia Pro のアドレスです。Apple からのメールを探してください（迷惑メールも確認してください）。",
          too_soon: "Yingxia Pro のアドレスは 90 日に 1 回変更できます：{date} から。",
          taken: "このアドレスはほかの Pro 会員が使っています。",
          not_sent: "Apple が招待を受け付けませんでした。1 分ほどしてからもう一度お試しください。",
        },
      },
      slots: { left: "今日の残り枠", full: "今日の枠はすべて埋まりました。次の枠は 20:00（UTC+8）に開きます。", bot: "ボットを開く", ask: "招待を受け取る" },
      claim: {
        get: "招待を受け取る",
        held: "枠を確保中",
        email: "メールアドレス",
        hint: "iCloud、me.com、mac.com、Gmail、Yahoo、QQ メール、Foxmail、163 メール、outlook.com、live.com、hotmail.com、msn.com、139.com、Proton Mail が使えます。本人確認のため 6 桁のコードをメールで送ります。",
        send: "コードを送信",
        cancel: "この枠を手放す",
        sent: "6 桁のコードを送りました：",
        code: "メールに届いた 6 桁のコード",
        confirm: "確認",
        resend: "もう一度送る",
        other: "別のアドレスにする",
        done: "招待を送りました",
        doneB: "Apple から {email} に Yingxia Beta の TestFlight 招待メールが届きます。iPhone か iPad で開いて「承認」をタップしてください。",
        expired: "10 分が過ぎたので、枠は戻されました。もう一度お試しください。",
        opensIn: "次の枠は 20:00（UTC+8）に開きます。あと {time}。",
        units: [" 時間", " 分"],
        bot: "Telegram ボットで申し込む",
        pro: "Pro 会員はボットに /pro を送ると Yingxia Pro に参加できます（枠は使いません）。",
        err: {
          invalid: "メールアドレスではありません。",
          domain: "iCloud、me.com、mac.com、Gmail、Yahoo、QQ メール、Foxmail、163 メール、outlook.com、live.com、hotmail.com、msn.com、139.com、Proton Mail のアドレスを使ってください。",
          invited: "このアドレスにはすでに Yingxia Beta の招待が届いています。Apple からのメール（迷惑メールも）を確認するか、TestFlight を開いてください。",
          removed: "このアドレスは Yingxia Beta を 7 日間使わなかったため外されました。{date} から再申請できます。",
          wait: "コードを送ったばかりです。1 分待ってからお試しください。",
          too_many: "このアドレスへのコードは今日はもう送れません。明日お試しください。",
          wrong: "コードが違います。あと {n} 回試せます。",
          no_code: "コードの期限が切れました。もう一度送ってください。",
          busy: "お使いのネットワークで確保中の枠が多すぎます。数分後にお試しください。",
          limit: "お使いのネットワークからの申し込みが今日は多すぎます。明日お試しいただくか、Telegram ボットをお使いください。",
          full: "今日の枠はちょうど埋まりました。",
          mail_failed: "メールを送れませんでした。アドレスを確認してください。",
          apple: "Apple が今は招待を受け付けませんでした。1 分後にもう一度「確認」を押してください。",
          slow_down: "試行回数が多すぎます。1 分待ってください。",
          other: "問題が発生しました。少し待ってからお試しください。",
        },
      },
    },
  },
  ko: {
    nav: "설치",
    l1: "모든 화면에",
    l2: "Yingxia를.",
    sub: "Mac 버전은 서명된 앱으로 바로 다운로드할 수 있습니다. iPhone, iPad, Apple TV 버전은 Apple의 공식 베타 앱 TestFlight에서 공개 베타로 제공되므로 컴퓨터도, 케이블도, 재서명도 필요 없습니다. cider로 IPA를 사이드로드하거나 AI 에이전트에게 맡길 수도 있습니다.",
    device: { mac: "Mac", ios: "iPhone·iPad", tv: "Apple TV" },
    req: { mac: "macOS 15 이상 · Apple 실리콘 또는 Intel", ios: "iOS·iPadOS 17 이상", tv: "tvOS 17 이상" },
    tag: { mac: "서명 및 공증 완료", ios: "프리뷰 · 사이드로드", tv: "프리뷰 · 사이드로드" },
    dl: { mac: "Mac용 다운로드", ios: "iPhone·iPad용 IPA 다운로드", tv: "Apple TV용 IPA 다운로드" },
    title: { mac: "Mac용 Yingxia", ios: "iPhone·iPad용 Yingxia", tv: "Apple TV용 Yingxia" },
    get: "다운로드",
    intel: "Intel 기반 Mac용 다운로드",
    how: "몇 단계면 설치 완료.",
    steps: {
      mac: [
        { t: "다운로드", b: "Apple의 서명과 공증을 받은 디스크 이미지를 받습니다." },
        { t: "응용 프로그램으로", b: "DMG를 열고 Yingxia를 응용 프로그램 폴더로 드래그합니다." },
        { t: "열고 구독 추가", b: "Yingxia를 실행하고 TVBox 구독 URL을 붙여 넣습니다." },
      ],
      ios: [
        { t: "IPA와 cider 받기", b: "iPhone·iPad용 IPA를 다운로드하고, macOS·Windows·Linux용 무료 사이드로드 도구 cider를 설치합니다." },
        { t: "로그인", b: "cider account login을 실행해 Apple 계정으로 로그인합니다. 무료 계정도 되며, 암호는 직접 입력합니다." },
        { t: "연결하고 신뢰", b: "USB 케이블로 연결하고 잠금을 해제해 '신뢰'를 탭한 뒤 cider device trust를 실행합니다." },
        { t: "서명하고 설치", b: "cider가 본인 계정으로 IPA에 서명하고 바로 설치합니다." },
        { t: "신뢰하고 재생", b: "기기의 설정 → 일반 → VPN 및 기기 관리에서 본인의 Apple 계정을 신뢰하고, 요청하면 개발자 모드를 켠 뒤 Yingxia를 엽니다." },
      ],
      tv: [
        { t: "IPA와 cider 받기", b: "Apple TV용 IPA를 다운로드하고, Apple TV와 같은 네트워크에 있는 Mac에 cider를 설치합니다. Apple TV 설치에는 Mac이 필요합니다." },
        { t: "로그인", b: "cider account login을 실행해 Apple 계정으로 로그인합니다. 무료 계정도 되며, 암호는 직접 입력합니다." },
        { t: "Xcode로 한 번 페어링", b: "Apple TV에서 설정 → 리모컨 및 기기 → 리모트 앱 및 기기를 엽니다. Mac에서 Xcode → Window → Devices and Simulators를 열고 Apple TV를 선택해 Pair를 클릭한 뒤 PIN을 입력합니다." },
        { t: "서명하고 설치", b: "cider가 IPA에 서명해 Wi-Fi로 보냅니다. 처음 설치는 몇 분 걸립니다." },
        { t: "재생 시작", b: "Apple TV에서 Yingxia를 열고 구독을 추가합니다." },
      ],
    },
    cli: { t: "직접 실행", b: "IPA가 있는 폴더에서 터미널로:", install: "cider 설치(macOS, Homebrew)", login: "Apple 계정 로그인", pair: "기기 페어링", sign: "서명하고 설치", pairTv: "Apple TV는 먼저 Xcode의 Devices and Simulators에서 한 번 페어링한 뒤 확인", win: "Windows에서는 릴리스 페이지에서 cider.exe를 받고 iTunes 또는 Apple Devices를 설치하세요. 나머지 명령은 같습니다." },
    agent: {
      t: "AI 에이전트에게 맡기기",
      b: "컴퓨터에서 명령을 실행할 수 있는 에이전트에 붙여 넣으세요. Yingxia의 에이전트용 설치 가이드를 읽고 cider를 대신 실행합니다.",
      works: "지원 에이전트",
      web: "웹 채팅으로는 설치할 수 없습니다. 에이전트의 데스크톱 앱이나 터미널 버전을 사용하세요.",
      prompt: {
        ios: "내 iPhone 또는 iPad에 Yingxia를 설치해 줘. 먼저 {skill}을 읽고 그대로 따라 줘. cider로 최신 iOS용 IPA({ipa})를 내 Apple 계정으로 서명해서 설치해 줘. 암호는 내가 직접 입력할게. 인증서를 취소할 수 있는 작업은 하기 전에 꼭 물어봐 줘.",
        tv: "이 Mac에서 내 Apple TV에 Yingxia를 설치해 줘. 먼저 {skill}을 읽고 그대로 따라 줘. cider로 최신 Apple TV용 IPA({ipa})를 내 Apple 계정으로 서명해서 Wi-Fi로 설치해 줘. 암호는 내가 직접 입력할게. 인증서를 취소할 수 있는 작업은 하기 전에 꼭 물어봐 줘.",
      },
    },
    copy: "복사",
    copied: "복사됨",
    modes: { label: "설치 방법", rec: "추천", testflight: "TestFlight", agent: "AI 에이전트", cli: "터미널", app: "앱" },
    copiedPrompt: "프롬프트를 복사했습니다. 에이전트에 붙여 넣으세요.",
    agentSteps: {
      ios: [
        { t: "프롬프트 복사", b: "'AI 에이전트'를 선택하면 자동으로 복사됩니다. 에이전트용 Yingxia 설치 가이드를 읽게 하는 프롬프트입니다." },
        { t: "에이전트에 붙여 넣기", b: "Mac, Windows, Linux에서 명령을 실행할 수 있는 에이전트(Claude Code, WorkBuddy, Doubao, Grok Build, Gemini CLI, Codex 등)에 붙여 넣습니다. IPA 다운로드와 cider 준비는 에이전트가 합니다." },
        { t: "연결하고 로그인", b: "USB로 기기를 연결하고 '신뢰'를 탭합니다. cider가 물으면 Apple 계정 암호는 직접 입력합니다." },
        { t: "신뢰하고 재생", b: "기기의 설정 → 일반 → VPN 및 기기 관리에서 본인의 Apple 계정을 신뢰하고, 요청하면 개발자 모드를 켠 뒤 Yingxia를 엽니다." },
      ],
      tv: [
        { t: "프롬프트 복사", b: "'AI 에이전트'를 선택하면 자동으로 복사됩니다. 에이전트용 Yingxia 설치 가이드를 읽게 하는 프롬프트입니다." },
        { t: "에이전트에 붙여 넣기", b: "Apple TV와 같은 네트워크에 있는 Mac의 에이전트를 사용합니다(Apple TV 설치에는 Mac이 필요합니다). IPA 다운로드와 cider 준비는 에이전트가 합니다." },
        { t: "페어링하고 로그인", b: "Apple TV에서 설정 → 리모컨 및 기기 → 리모트 앱 및 기기를 엽니다. 처음에는 Mac의 Xcode에서 TV에 표시된 PIN으로 페어링합니다. Apple 계정 암호는 cider에 직접 입력합니다." },
        { t: "재생 시작", b: "처음 설치는 Wi-Fi로 몇 분 걸립니다. 그런 다음 Apple TV에서 Yingxia를 엽니다." },
      ],
    },
    appSteps: {
      ios: [
        { t: "IPA 다운로드", b: "위에서 iPhone·iPad용 IPA를 받습니다." },
        { t: "사이드로드 앱 받기", b: "Impactor, iloader, Sideloadly 중 하나(모두 무료). 링크는 아래에 있습니다." },
        { t: "로그인하고 IPA 추가", b: "USB로 연결해 '신뢰'를 탭하고, Apple 계정으로 로그인한 뒤 IPA를 추가해 설치를 시작합니다." },
        { t: "신뢰하고 재생", b: "기기의 설정 → 일반 → VPN 및 기기 관리에서 본인의 Apple 계정을 신뢰하고, 요청하면 개발자 모드를 켠 뒤 Yingxia를 엽니다." },
      ],
      tv: [
        { t: "IPA 다운로드", b: "위에서 Apple TV용 IPA를 받습니다." },
        { t: "사이드로드 앱 받기", b: "Impactor 또는 Mac용 Sideloadly. iloader는 Apple TV를 지원하지 않습니다." },
        { t: "페어링하고 설치", b: "Apple TV에서 리모트 앱 및 기기를 열어 둔 채 PIN으로 페어링하고, Apple 계정으로 로그인해 IPA를 추가합니다." },
        { t: "재생 시작", b: "Apple TV에서 Yingxia를 엽니다." },
      ],
    },
    apps: { t: "사이드로드 앱", b: "본인 Apple 계정으로 IPA에 서명하는 무료 앱입니다. 아래 공식 링크에서만 다운로드하세요.", impactor: "macOS·Windows·Linux · iPhone, iPad, Apple TV", iloader: "macOS·Windows·Linux · iPhone, iPad", sideloadly: "macOS·Windows · Apple TV는 Mac에서" },
    keep: {
      t: "서명 유지",
      b: "사이드로드한 앱은 서명이 만료되면 열리지 않습니다. 만료 전에 갱신하세요. --refresh로 서명했다면 cider refresh run을, 앱으로 설치했다면 그 앱의 갱신 기능을 쓰면 됩니다.",
      free: "무료 Apple 계정",
      freeTime: "7일",
      paid: "Apple Developer Program",
      paidTime: "1년",
      tip: "같은 Apple 계정으로 다시 설치하면 즐겨찾기와 기록이 그대로 유지됩니다.",
    },
    guide: "전체 가이드 및 문제 해결",
    tf: {
      tag: "공개 베타 · TestFlight",
      join: "베타 참여하기",
      t: "스캔해서 베타 참여",
      here: { ios: "TestFlight가 없다면 먼저 App Store에서 받은 뒤, 여기서 초대를 받으세요.", tv: "이 기기가 Apple TV와 같은 Apple 계정이라면 여기서 초대를 열어 TestFlight에서 수락한 뒤 TV에서 설치하세요." },
      open: "초대 열기",
      app: "TestFlight 받기",
      steps: {
        ios: [
          { t: "TestFlight 받기", b: "iPhone 또는 iPad의 App Store에서 Apple의 무료 베타 앱인 TestFlight를 설치하세요." },
          { t: "초대 받기", b: "‘초대 받기’를 눌러 오늘 자리를 10분 동안 잡아 두고, 지원되는 이메일 주소와 이메일로 받은 6자리 코드를 입력하세요. 매일 20:00(UTC+8)에 100자리가 열립니다." },
          { t: "수락하고 설치하기", b: "Apple이 Yingxia Beta 초대 이메일을 보냅니다. iPhone 또는 iPad에서 열고 TestFlight에서 수락을 탭한 다음 설치를 탭하세요." },
        ],
        tv: [
          { t: "두 기기에 TestFlight 받기", b: "Apple TV와 iPhone 또는 iPad에 App Store에서 TestFlight를 설치합니다. 두 기기 모두 같은 Apple 계정이어야 합니다. Apple TV용 TestFlight는 tvOS 18 이상이 필요합니다." },
          { t: "iPhone에서 수락", b: "코드를 스캔하거나 iPhone·iPad에서 초대를 열고, TestFlight에서 ‘수락’을 탭합니다." },
          { t: "Apple TV에서 설치", b: "Apple TV에서 TestFlight를 열고 Yingxia for Apple TV를 골라 ‘설치’를 선택합니다." },
        ],
      },
      keep: { t: "업데이트는 자동으로", b: "새 빌드가 나오면 TestFlight가 알려 줍니다. 자동 업데이트를 켜 두면 이전 빌드가 만료되기 전에 새 빌드를 알아서 설치합니다.", days: "90일", daysLabel: "베타 빌드별 사용 기간", devices: "30", devicesLabel: "Apple 계정당 기기 수" },
      pro: {
        tag: "Yingxia Pro",
        t: "Pro로 매일 기다릴 필요 없이.",
        cta: "Pro로 기다림 없이",
        b: "Yingxia Pro는 평생 쓰는 교환 코드입니다. Pro 회원은 전용 TestFlight 앱 Yingxia Pro에 언제든 참여할 수 있어, 매일 자리를 잡거나 20:00을 기다릴 필요가 없습니다. 코드는 한 번만 쓸 수 있어 선물로도 줄 수 있습니다.",
        life: "평생",
        lifeLabel: "한 번 결제, 갱신 없음",
        wait: "대기 없음",
        waitLabel: "전용 TestFlight 앱",
        ifdian: "ifdian(爱发电)에서 구매",
        pay: "WeChat Pay·Alipay",
        stars: "Telegram Stars로 결제",
        after: "Telegram Stars로 결제했다면 봇이 코드를 보내 줍니다. /redeem과 코드, 이어서 /pro와 지원되는 이메일 주소를 보내세요.",
      },
      proClaim: {
        t: "ifdian에서 구매하셨나요? 여기서 받으세요.",
        b: "ifdian 주문 번호(ifdian의 '내 주문'에 있는 긴 숫자)를 입력하세요. Telegram은 필요 없습니다. 여기서 Pro가 활성화되고 Yingxia Pro 초대도 받을 수 있습니다.",
        order: "ifdian 주문 번호",
        go: "Pro 받기",
        again: "다른 주문 번호 사용",
        ok: "Pro가 활성화되었습니다",
        next: "이제 Yingxia Pro의 TestFlight 초대를 받으세요.",
        hint: "평소 쓰는 이메일 주소를 입력하세요. Apple이 TestFlight 초대 메일을 그 주소로 보냅니다.",
        gifts: "이 주문에는 선물할 수 있는 Pro 코드가 {n}개 더 있습니다. 각 코드는 한 번만 쓸 수 있으며, 앱의 '설정 › 계정'이나 @yingxia_sup_bot에 /redeem을 보내 사용합니다:",
        check: "이 주소로 초대를 보낼까요?",
        checkB: "철자를 확인하세요. 주소는 90일에 한 번만 바꿀 수 있습니다.",
        send: "초대 보내기",
        edit: "수정",
        done: "초대를 보냈습니다",
        doneB: "Apple이 {email}(으)로 Yingxia Pro의 TestFlight 초대 메일을 보냅니다. iPhone이나 iPad에서 열고 '수락'을 탭하세요.",
        invited: "Yingxia Pro 초대는 {email}(으)로 보냈습니다. 그 주소에서 Apple의 메일을 찾아보거나(스팸함도 확인하세요), 그 Apple 계정의 TestFlight를 여세요.",
        changeFrom: "{date}부터 주소를 바꿀 수 있습니다.",
        noPro: "이 주문에는 더 이상 Pro가 없습니다. 잘못된 것 같다면 Yingxia Telegram 그룹에 문의하세요.",
        err: {
          order: "주문 번호가 아닙니다. ifdian의 '내 주문'에 있는 긴 숫자입니다.",
          closed: "지금은 받을 수 없습니다. 나중에 다시 시도하세요.",
          not_found: "이 번호의 Yingxia 주문이 없습니다. ifdian의 '내 주문'에서 확인하세요.",
          unpaid: "이 주문은 아직 결제가 완료되지 않았습니다.",
          other_item: "이 주문은 Yingxia Pro 주문이 아닙니다.",
          unreachable: "지금은 ifdian에 연결할 수 없습니다. 몇 분 뒤 다시 시도하세요.",
          telegram: "이 주문은 Telegram 봇에서 이미 받았고, 코드는 봇에 있습니다. @yingxia_sup_bot에 /paysupport를 보내 확인하고, /pro로 초대를 받으세요.",
          disposable: "일회용 이메일은 사용할 수 없습니다. 평소 쓰는 주소를 입력하세요.",
          no_mail: "이 주소는 메일을 받을 수 없습니다. @ 뒤 부분을 확인하세요.",
          current: "이미 Yingxia Pro 주소로 등록된 주소입니다. 그 주소에서 Apple의 메일을 찾아보세요(스팸함도 확인하세요).",
          too_soon: "Yingxia Pro 주소는 90일에 한 번 바꿀 수 있습니다: {date}부터.",
          taken: "다른 Pro 회원이 이미 사용 중인 주소입니다.",
          not_sent: "Apple이 방금 초대를 받지 않았습니다. 1분 뒤 다시 시도하세요.",
        },
      },
      slots: { left: "오늘 남은 자리", full: "오늘 자리는 모두 찼습니다. 다음 자리는 20:00(UTC+8)에 열립니다.", bot: "봇 열기", ask: "초대 받기" },
      claim: {
        get: "초대 받기",
        held: "자리를 잡아 두었습니다",
        email: "이메일 주소",
        hint: "iCloud, me.com, mac.com, Gmail, Yahoo, QQ 메일, Foxmail, 163 메일, outlook.com, live.com, hotmail.com, msn.com, 139.com, Proton Mail을 쓸 수 있습니다. 본인 확인을 위해 6자리 코드를 이메일로 보냅니다.",
        send: "코드 보내기",
        cancel: "이 자리 반납하기",
        sent: "6자리 코드를 보낸 주소:",
        code: "이메일로 받은 6자리 코드",
        confirm: "확인",
        resend: "다시 보내기",
        other: "다른 주소 쓰기",
        done: "초대를 보냈습니다",
        doneB: "Apple이 {email}(으)로 Yingxia Beta TestFlight 초대 메일을 보냅니다. iPhone이나 iPad에서 열고 ‘수락’을 탭하세요.",
        expired: "10분이 지나 자리가 반납되었습니다. 다시 시도하세요.",
        opensIn: "다음 자리는 20:00(UTC+8)에 열립니다. {time} 남았습니다.",
        units: ["시간", "분"],
        bot: "텔레그램 봇으로 신청하기",
        pro: "Pro 회원은 봇에 /pro를 보내 Yingxia Pro에 참여할 수 있습니다(자리를 쓰지 않음).",
        err: {
          invalid: "이메일 주소가 아닙니다.",
          domain: "iCloud, me.com, mac.com, Gmail, Yahoo, QQ 메일, Foxmail, 163 메일, outlook.com, live.com, hotmail.com, msn.com, 139.com, Proton Mail 주소를 사용하세요.",
          invited: "이 주소는 이미 Yingxia Beta 초대를 받았습니다. Apple 메일(스팸함도)을 확인하거나 TestFlight를 여세요.",
          removed: "이 주소는 7일 동안 Yingxia Beta를 쓰지 않아 제외되었습니다. {date}부터 다시 신청할 수 있습니다.",
          wait: "방금 코드를 보냈습니다. 1분 뒤에 다시 시도하세요.",
          too_many: "오늘 이 주소로 보낸 코드가 너무 많습니다. 내일 다시 시도하세요.",
          wrong: "코드가 맞지 않습니다. {n}번 더 시도할 수 있습니다.",
          no_code: "코드가 만료되었습니다. 새 코드를 받으세요.",
          busy: "지금 사용 중인 네트워크에서 잡아 둔 자리가 너무 많습니다. 몇 분 뒤에 다시 시도하세요.",
          limit: "오늘 이 네트워크에서 시도가 너무 많았습니다. 내일 다시 시도하거나 텔레그램 봇을 이용하세요.",
          full: "오늘 자리가 방금 모두 찼습니다.",
          mail_failed: "이메일을 보내지 못했습니다. 주소를 확인하세요.",
          apple: "Apple이 지금 초대를 받지 않았습니다. 1분 뒤에 다시 ‘확인’을 누르세요.",
          slow_down: "시도가 너무 많습니다. 1분 기다리세요.",
          other: "문제가 생겼습니다. 잠시 후 다시 시도하세요.",
        },
      },
    },
  },
  "zh-Hant": {
    nav: "安裝",
    l1: "每一塊螢幕，",
    l2: "都有映匣。",
    sub: "Mac 版提供已簽署的下載檔。iPhone、iPad 與 Apple TV 版正在 Apple 官方的測試版 App TestFlight 公開測試，不需要電腦、傳輸線，也不用重新簽署。你也可以用 cider 側載 IPA，或交給 AI 代理處理。",
    device: { mac: "Mac", ios: "iPhone 與 iPad", tv: "Apple TV" },
    req: { mac: "macOS 15 以上 · Apple 晶片或 Intel", ios: "iOS 與 iPadOS 17 以上", tv: "tvOS 17 以上" },
    tag: { mac: "已簽署並公證", ios: "預覽 · 側載", tv: "預覽 · 側載" },
    dl: { mac: "下載 Mac 版", ios: "下載 iPhone 與 iPad 版 IPA", tv: "下載 Apple TV 版 IPA" },
    title: { mac: "映匣 Mac 版", ios: "映匣 iPhone 與 iPad 版", tv: "映匣 Apple TV 版" },
    get: "下載",
    intel: "下載 Intel 處理器 Mac 版",
    how: "幾個步驟就能安裝。",
    steps: {
      mac: [
        { t: "下載", b: "取得經 Apple 簽署與公證的磁碟映像檔。" },
        { t: "拖進應用程式", b: "打開 DMG，把映匣拖到「應用程式」檔案夾。" },
        { t: "打開並加入訂閱", b: "啟動映匣，貼上你的 TVBox 訂閱網址。" },
      ],
      ios: [
        { t: "取得 IPA 與 cider", b: "下載 iPhone 與 iPad 版 IPA，再安裝 cider：適用 macOS、Windows 與 Linux 的免費側載工具。" },
        { t: "登入", b: "執行 cider account login，用你的 Apple 帳號登入。免費帳號也可以，密碼由你自己輸入。" },
        { t: "連接並信任", b: "用 USB 線連接裝置，解鎖後點一下「信任」，再執行 cider device trust。" },
        { t: "簽署並安裝", b: "cider 會用你的帳號簽署 IPA，並直接安裝。" },
        { t: "信任並播放", b: "在裝置的「設定」→「一般」→「VPN 與裝置管理」信任你的 Apple 帳號，若有提示請開啟「開發者模式」，然後打開映匣。" },
      ],
      tv: [
        { t: "取得 IPA 與 cider", b: "下載 Apple TV 版 IPA，並在與 Apple TV 同一個網路的 Mac 上安裝 cider。安裝到 Apple TV 需要 Mac。" },
        { t: "登入", b: "執行 cider account login，用你的 Apple 帳號登入。免費帳號也可以，密碼由你自己輸入。" },
        { t: "用 Xcode 配對一次", b: "在 Apple TV 前往「設定」→「遙控器與裝置」→「Remote App 與裝置」。在 Mac 上打開 Xcode →「Window」→「Devices and Simulators」，選擇 Apple TV、按「Pair」並輸入 PIN 碼。" },
        { t: "簽署並安裝", b: "cider 會簽署 IPA 並透過 Wi-Fi 傳送。第一次安裝需要幾分鐘。" },
        { t: "開始播放", b: "在 Apple TV 上打開映匣，加入你的訂閱。" },
      ],
    },
    cli: { t: "自己動手", b: "在 IPA 所在的檔案夾開啟終端機：", install: "安裝 cider（macOS、Homebrew）", login: "登入 Apple 帳號", pair: "配對裝置", sign: "簽署並安裝", pairTv: "先在 Xcode 的「Devices and Simulators」配對 Apple TV 一次，再確認已列出", win: "在 Windows 上，請從發佈頁面下載 cider.exe，並安裝 iTunes 或 Apple Devices；其他指令相同。" },
    agent: {
      t: "交給 AI 代理",
      b: "把這段提示貼到能在你電腦上執行指令的代理。它會先讀映匣給代理看的安裝指南，再替你執行 cider。",
      works: "支援的代理",
      web: "網頁版聊天無法安裝，請使用代理的桌面版或終端機版本。",
      prompt: {
        ios: "幫我把映匣安裝到我的 iPhone 或 iPad。請先閱讀 {skill} 並照著做：用 cider 以我的 Apple 帳號簽署並安裝最新的 iOS 版 IPA（{ipa}）。密碼由我自己輸入；任何可能撤銷憑證的操作，請先問我。",
        tv: "幫我從這台 Mac 把映匣安裝到我的 Apple TV。請先閱讀 {skill} 並照著做：用 cider 以我的 Apple 帳號簽署最新的 Apple TV 版 IPA（{ipa}），並透過 Wi-Fi 安裝。密碼由我自己輸入；任何可能撤銷憑證的操作，請先問我。",
      },
    },
    copy: "拷貝",
    copied: "已拷貝",
    modes: { label: "安裝方式", rec: "推薦", testflight: "TestFlight", agent: "AI 代理", cli: "終端機", app: "App" },
    copiedPrompt: "已拷貝提示，貼到你的代理即可。",
    agentSteps: {
      ios: [
        { t: "拷貝提示", b: "選擇「AI 代理」就會自動拷貝。這段提示會讓代理去讀映匣給代理看的安裝指南。" },
        { t: "貼到你的代理", b: "貼到能在 Mac、Windows 或 Linux 上執行指令的代理，例如 Claude Code、WorkBuddy、豆包、Grok Build、Gemini CLI 或 Codex。下載 IPA、準備 cider 都由代理處理。" },
        { t: "連接並登入", b: "用 USB 連接裝置並點「信任」。cider 詢問時，Apple 帳號密碼由你自己輸入。" },
        { t: "信任並播放", b: "在裝置的「設定」→「一般」→「VPN 與裝置管理」信任你的 Apple 帳號，若有提示請開啟「開發者模式」，然後打開映匣。" },
      ],
      tv: [
        { t: "拷貝提示", b: "選擇「AI 代理」就會自動拷貝。這段提示會讓代理去讀映匣給代理看的安裝指南。" },
        { t: "貼到你的代理", b: "請使用與 Apple TV 同一網路的 Mac 上的代理（安裝到 Apple TV 需要 Mac）。下載 IPA、準備 cider 都由代理處理。" },
        { t: "配對並登入", b: "在 Apple TV 前往「設定」→「遙控器與裝置」→「Remote App 與裝置」。第一次需要在 Mac 的 Xcode 用電視上的 PIN 碼配對。Apple 帳號密碼由你自己輸入到 cider。" },
        { t: "開始播放", b: "第一次透過 Wi-Fi 安裝需要幾分鐘，完成後在 Apple TV 上打開映匣。" },
      ],
    },
    appSteps: {
      ios: [
        { t: "下載 IPA", b: "從上方取得 iPhone 與 iPad 版 IPA。" },
        { t: "取得側載 App", b: "Impactor、iloader 或 Sideloadly，全都免費，連結在下方。" },
        { t: "登入並加入 IPA", b: "用 USB 連接並點「信任」，用 Apple 帳號登入，加入 IPA 後開始安裝。" },
        { t: "信任並播放", b: "在裝置的「設定」→「一般」→「VPN 與裝置管理」信任你的 Apple 帳號，若有提示請開啟「開發者模式」，然後打開映匣。" },
      ],
      tv: [
        { t: "下載 IPA", b: "從上方取得 Apple TV 版 IPA。" },
        { t: "取得側載 App", b: "Impactor，或 Mac 版 Sideloadly。iloader 不支援 Apple TV。" },
        { t: "配對並安裝", b: "在 Apple TV 開著「Remote App 與裝置」畫面，用 PIN 碼配對，以 Apple 帳號登入並加入 IPA。" },
        { t: "開始播放", b: "在 Apple TV 上打開映匣。" },
      ],
    },
    apps: { t: "側載 App", b: "用你的 Apple 帳號簽署 IPA 的免費 App。請只從以下官方連結下載。", impactor: "macOS、Windows、Linux · iPhone、iPad、Apple TV", iloader: "macOS、Windows、Linux · iPhone、iPad", sideloadly: "macOS、Windows · Apple TV 需使用 Mac" },
    keep: {
      t: "保持簽署有效",
      b: "側載的 App 在簽署到期後就無法開啟。請在到期前續簽：用 --refresh 簽署的話執行 cider refresh run，用 App 安裝的話使用該 App 的更新功能。",
      free: "免費 Apple 帳號",
      freeTime: "7 天",
      paid: "Apple Developer Program",
      paidTime: "1 年",
      tip: "用同一個 Apple 帳號重新安裝，收藏與紀錄都會保留。",
    },
    guide: "完整指南與疑難排解",
    tf: {
      tag: "公開測試版 · TestFlight",
      join: "加入測試",
      t: "掃描加入測試",
      here: { ios: "如果這台裝置還沒有 TestFlight，請先從 App Store 下載，再在這裡取得邀請。", tv: "如果這台裝置與 Apple TV 使用同一個 Apple 帳號，就在這裡打開邀請、在 TestFlight 點「接受」，再到電視上安裝。" },
      open: "打開邀請",
      app: "取得 TestFlight",
      steps: {
        ios: [
          { t: "取得 TestFlight", b: "在 iPhone 或 iPad 的 App Store 安裝 Apple 免費的測試版 App：TestFlight。" },
          { t: "取得邀請", b: "點「取得邀請」為你保留今天的一個名額 10 分鐘，輸入支援的電子郵件地址，再輸入郵件裡的 6 位數驗證碼。每天 20:00（UTC+8）開放 100 個名額。" },
          { t: "接受並安裝", b: "Apple 會寄來映匣 Beta 的邀請。在 iPhone 或 iPad 上打開，在 TestFlight 點「接受」，再點「安裝」。" },
        ],
        tv: [
          { t: "兩台都裝 TestFlight", b: "在 Apple TV 和 iPhone 或 iPad 上，從 App Store 安裝 TestFlight，兩台都要登入同一個 Apple 帳號。Apple TV 上的 TestFlight 需要 tvOS 18 以上。" },
          { t: "在 iPhone 上接受", b: "掃描條碼，或在 iPhone、iPad 上打開邀請，然後在 TestFlight 點「接受」。" },
          { t: "在 Apple TV 上安裝", b: "在 Apple TV 打開 TestFlight，選擇 Yingxia for Apple TV，再選「安裝」。" },
        ],
      },
      keep: { t: "自動保持最新", b: "有新版本時 TestFlight 會通知你；開啟自動更新後，會在舊版本到期前自動安裝新版本。", days: "90 天", daysLabel: "每個測試版本的可用期限", devices: "30", devicesLabel: "每個 Apple 帳號可安裝的裝置數" },
      pro: {
        tag: "映匣 Pro",
        t: "升級 Pro，不用每天搶名額。",
        cta: "用 Pro 免排隊",
        b: "映匣 Pro 是終身兌換碼。Pro 會員可以隨時加入專屬的 TestFlight App「映匣 Pro」：不佔每日名額，也不用等到 20:00。兌換碼只能用一次，也可以送人。",
        life: "終身",
        lifeLabel: "一次付款，無需續費",
        wait: "免排隊",
        waitLabel: "專屬的 TestFlight App",
        ifdian: "在愛發電購買",
        pay: "微信支付、支付寶",
        stars: "用 Telegram Stars 付款",
        after: "用 Telegram Stars 付款的話，機器人會傳給你兌換碼：發送 /redeem 加兌換碼，再發送 /pro 加上支援的電子郵件地址。",
      },
      proClaim: {
        t: "在愛發電購買了？在這裡領取。",
        b: "輸入愛發電訂單號（在愛發電「我的訂單」裡那串很長的數字）。不需要 Telegram：在這裡就能開通 Pro，並取得映匣 Pro 的邀請。",
        order: "愛發電訂單號",
        go: "領取 Pro",
        again: "使用其他訂單號",
        ok: "Pro 已開通",
        next: "接下來取得映匣 Pro 的 TestFlight 邀請。",
        hint: "輸入你平常使用的信箱，Apple 會把 TestFlight 邀請寄到這裡。",
        gifts: "這筆訂單還有 {n} 個 Pro 兌換碼可以送人。每個只能用一次，可在 App 的「設定 › 帳號」或給 @yingxia_sup_bot 發送 /redeem 兌換：",
        check: "要把邀請寄到這個信箱嗎？",
        checkB: "請檢查拼寫。信箱每 90 天只能更換一次。",
        send: "寄出邀請",
        edit: "修改",
        done: "邀請已寄出",
        doneB: "Apple 會把映匣 Pro 的 TestFlight 邀請寄到 {email}。在 iPhone 或 iPad 上打開它，點一下「接受」。",
        invited: "你的映匣 Pro 邀請已寄到 {email}。請在這個信箱找 Apple 的郵件（也看看垃圾郵件），或在登入該 Apple 帳號的裝置上打開 TestFlight。",
        changeFrom: "{date} 起可以更換信箱。",
        noPro: "這筆訂單已經沒有 Pro 了。如果有誤，請在映匣 Telegram 群組詢問。",
        err: {
          order: "這不是訂單號。訂單號是愛發電「我的訂單」裡那串很長的數字。",
          closed: "暫時無法領取，請稍後再試。",
          not_found: "找不到這個訂單號的映匣訂單。請在愛發電「我的訂單」裡核對。",
          unpaid: "這筆訂單還沒有付款成功。",
          other_item: "這筆訂單不是映匣 Pro。",
          unreachable: "暫時連不上愛發電，請過幾分鐘再試。",
          telegram: "這筆訂單已在 Telegram 機器人裡領取，兌換碼在那裡。給 @yingxia_sup_bot 發送 /paysupport 查看，發送 /pro 取得邀請。",
          disposable: "不接受一次性信箱，請使用你平常使用的信箱。",
          no_mail: "這個信箱收不到郵件，請檢查 @ 後面的部分。",
          current: "這已經是你的映匣 Pro 信箱了。請在這個信箱找 Apple 的郵件（也看看垃圾郵件）。",
          too_soon: "映匣 Pro 信箱每 90 天可以更換一次：{date} 起。",
          taken: "這個信箱已被另一位 Pro 會員使用。",
          not_sent: "Apple 暫時沒有接受這個邀請，請一分鐘後再試。",
        },
      },
      slots: { left: "今天剩餘名額", full: "今天的名額已經發完，下一批在 20:00（UTC+8）開放。", bot: "打開機器人", ask: "取得邀請" },
      claim: {
        get: "取得邀請",
        held: "名額已為你保留",
        email: "你的電子郵件地址",
        hint: "支援 iCloud、me.com、mac.com、Gmail、Yahoo、QQ 郵箱、Foxmail、163 郵箱、outlook.com、live.com、hotmail.com、msn.com、139.com 和 Proton Mail。我們會寄一組 6 位數驗證碼，確認信箱是你的。",
        send: "寄送驗證碼",
        cancel: "放棄這個名額",
        sent: "驗證碼已寄到",
        code: "郵件裡的 6 位數驗證碼",
        confirm: "確認",
        resend: "重新寄送",
        other: "換一個地址",
        done: "邀請已在路上",
        doneB: "Apple 會把映匣 Beta 的 TestFlight 邀請寄到 {email}。在 iPhone 或 iPad 上打開這封郵件，點「接受」。",
        expired: "10 分鐘已到，名額已經放回。可以再試一次。",
        opensIn: "下一批名額在 20:00（UTC+8）開放，還有 {time}。",
        units: [" 小時", " 分鐘"],
        bot: "改用 Telegram 機器人申請",
        pro: "Pro 會員：給機器人發 /pro 加入映匣 Pro，不佔名額。",
        err: {
          invalid: "這不是信箱地址。",
          domain: "請使用 iCloud、me.com、mac.com、Gmail、Yahoo、QQ 郵箱、Foxmail、163 郵箱、outlook.com、live.com、hotmail.com、msn.com、139.com 或 Proton Mail 的地址。",
          invited: "這個地址已經收到映匣 Beta 的邀請。請在信箱裡找 Apple 的郵件（也看看垃圾郵件），或打開 TestFlight。",
          removed: "這個地址因 7 天沒有使用映匣 Beta 被移除，{date} 起可以重新申請。",
          wait: "剛寄出驗證碼，請等一分鐘再試。",
          too_many: "這個地址今天的驗證碼次數太多了，明天再試。",
          wrong: "驗證碼不對，還可以試 {n} 次。",
          no_code: "驗證碼已失效，請重新寄送。",
          busy: "你的網路目前保留的名額太多了，請幾分鐘後再試。",
          limit: "你的網路今天嘗試太多次了，明天再試，或改用 Telegram 機器人。",
          full: "今天的名額剛剛發完了。",
          mail_failed: "郵件寄不出去，請檢查地址。",
          apple: "Apple 暫時沒有接受邀請，請一分鐘後再按一次「確認」。",
          slow_down: "嘗試太多次了，請等一分鐘。",
          other: "出了點問題，請稍後再試。",
        },
      },
    },
  },
};
