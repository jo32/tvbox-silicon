import { SFSymbol } from "./SFSymbol";
import { useCallback, useEffect, useRef, useState, type ComponentType, type FormEvent } from "react";
import { useI18n } from "../i18n/I18nProvider";
import { INSTALL, type InstallCopy, type Mode, type Platform, type Sideload } from "../i18n/install-strings";
import { AGENTS, BOT, CIDER, IFDIAN_PRO, DOWNLOADS, ILOADER, IMPACTOR, INSTALL_GUIDE, INSTALL_SKILL, MAC_INTEL_DOWNLOAD, SIDELOADLY, TESTFLIGHT, TESTFLIGHT_APP, TF_API, TF_SLOTS } from "./controls";
import { AppleTVIcon, IPhoneIPadIcon, MacIcon } from "./icons-devices";
import { Reveal } from "./Reveal";

const PLATFORMS: { id: Platform; Icon: ComponentType }[] = [
  { id: "mac", Icon: MacIcon },
  { id: "ios", Icon: IPhoneIPadIcon },
  { id: "tv", Icon: AppleTVIcon },
];

/** Ways to install, recommended first: TestFlight, then the sideloading modes. */
const MODES: { id: Mode; icon: string }[] = [
  { id: "testflight", icon: "arrow.down.circle" },
  { id: "agent", icon: "sparkles" },
  { id: "cli", icon: "terminal" },
  { id: "app", icon: "laptopcomputer.and.iphone" },
];

// Links like /#install-tv open a specific tab; /#pro opens iPhone & iPad at the Pro card (the bot links there).
function hashPlatform(): Platform | null {
  if (location.hash === "#pro") return "ios";
  const match = /^#install-(mac|ios|tv)$/.exec(location.hash);
  return match ? (match[1] as Platform) : null;
}

// iPadOS reports itself as a Mac, so only phones and older iPads land on the iOS tab.
function initialPlatform(): Platform {
  return hashPlatform() ?? (/iPhone|iPad|iPod/.test(navigator.userAgent) ? "ios" : "mac");
}

// On an iPhone or iPad (iPadOS included: a "Mac" with touch), the TestFlight link opens right here, so there's nothing to scan.
function onAppleMobile() {
  return /iPhone|iPad|iPod/.test(navigator.userAgent) || (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1);
}

/** The prompt for an AI agent: it reads the install skill, then runs cider. */
function agentPrompt(copy: InstallCopy, platform: Sideload) {
  return copy.agent.prompt[platform].replace("{skill}", INSTALL_SKILL).replace("{ipa}", DOWNLOADS[platform]);
}

async function copyText(text: string) {
  try {
    await navigator.clipboard.writeText(text);
  } catch {
    // Older browsers and non-secure contexts: copy through a hidden selection.
    const area = document.createElement("textarea");
    area.value = text;
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.append(area);
    area.select();
    document.execCommand("copy");
    area.remove();
  }
}

export function Install() {
  const { lang } = useI18n();
  const copy = INSTALL[lang];
  // Starts on the Mac tab, as prerendered, then picks the visitor's tab after hydration.
  const [platform, setPlatform] = useState<Platform>("mac");
  const [mode, setMode] = useState<Mode>("testflight");
  const [onDevice, setOnDevice] = useState(false);
  // Set when a mode is picked: scroll to its content (the prompt for AI agent, else the steps).
  const [jump, setJump] = useState<{ mode: Mode; at: number } | null>(null);
  const [autoCopied, setAutoCopied] = useState(0);
  const promptRef = useRef<HTMLDivElement>(null);
  const howRef = useRef<HTMLDivElement>(null);
  const sideload = platform !== "mac";
  const testflight = sideload && mode === "testflight";

  // /#pro: once the iPhone & iPad tab shows the Pro card, bring it into view.
  useEffect(() => {
    if (testflight && platform === "ios" && location.hash === "#pro") requestAnimationFrame(() => document.getElementById("pro")?.scrollIntoView({ block: "start" }));
  }, [testflight, platform]);

  useEffect(() => {
    setPlatform(initialPlatform());
    setOnDevice(onAppleMobile());
    const onHash = () => {
      const next = hashPlatform();
      if (next) setPlatform(next);
    };
    addEventListener("hashchange", onHash);
    return () => removeEventListener("hashchange", onHash);
  }, []);

  useEffect(() => {
    if (!jump) return;
    // Side by side (wide screens), the steps and the card show together; stacked, jump to the prompt itself.
    const toPrompt = jump.mode === "agent" && !matchMedia("(min-width: 861px)").matches;
    const target = toPrompt ? promptRef.current : howRef.current;
    target?.scrollIntoView({ behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth", block: toPrompt ? "center" : "start" });
  }, [jump]);

  const choose = (next: Mode) => {
    if (!sideload) return;
    setMode(next);
    // AI agent is the shortcut: picking it copies the prompt, so the visitor can paste it straight away.
    if (next === "agent") {
      void copyText(agentPrompt(copy, platform));
      setAutoCopied(Date.now());
    }
    setJump({ mode: next, at: Date.now() });
  };

  const steps = !sideload ? copy.steps.mac : mode === "agent" ? copy.agentSteps[platform] : mode === "app" ? copy.appSteps[platform] : copy.steps[platform];

  return (
    <section className="section install" id="install">
      <Reveal>
        <h2 className="headline small">
          <span className="sans">{copy.l1}</span>
          <span className="serif">{copy.l2}</span>
        </h2>
      </Reveal>
      <Reveal as="p" className="lead">
        {copy.sub}
      </Reveal>

      <Reveal>
        <div className="tabnav" role="tablist" aria-label={copy.nav}>
          {PLATFORMS.map(({ id, Icon }) => (
            <button
              key={id}
              type="button"
              role="tab"
              id={`install-${id}`}
              aria-selected={platform === id}
              aria-controls="install-panel"
              className={platform === id ? "tab on" : "tab"}
              onClick={() => setPlatform(id)}
            >
              <span className="tab-icon">
                <Icon />
              </span>
              <span>{copy.device[id]}</span>
            </button>
          ))}
        </div>
      </Reveal>

      <div className="install-panel" id="install-panel" role="tabpanel" aria-labelledby={`install-${platform}`}>
        <div className="showcase" key={platform}>
          <p className={sideload && !testflight ? "eyebrow" : "eyebrow signed"}>{testflight ? copy.tf.tag : copy.tag[platform]}</p>
          <h3 className="product">{copy.title[platform]}</h3>
          <p className="product-req">{copy.req[platform]}</p>
          <div className="product-actions">
            {testflight ? (
              platform === "ios" ? (
                <a className="btn-blue" href="#tf-claim" onClick={(event) => { event.preventDefault(); dispatchEvent(new Event(CLAIM_EVENT)); }}>
                  {copy.tf.claim.get}
                </a>
              ) : (
                <a className="btn-blue" href={TESTFLIGHT[platform]} target="_blank" rel="noreferrer">
                  {copy.tf.join}
                </a>
              )
            ) : (
              <a className="btn-blue" href={DOWNLOADS[platform]}>
                {copy.get}
              </a>
            )}
            {platform === "mac" && (
              <a className="link-blue" href={MAC_INTEL_DOWNLOAD}>
                {copy.intel} <SFSymbol name="chevron.right" />
              </a>
            )}
          </div>
          {sideload && (
            <div className="modes-wrap">
              <p className="modes-label" id="install-mode-label">{copy.modes.label}</p>
              <div className="modes" role="radiogroup" aria-labelledby="install-mode-label">
                {MODES.map(({ id, icon }) => (
                  <button key={id} type="button" role="radio" aria-checked={mode === id} className={mode === id ? "mode on" : "mode"} onClick={() => choose(id)}>
                    <SFSymbol name={icon} />
                    <span>{copy.modes[id]}</span>
                    {id === "testflight" && <span className="mode-rec">{copy.modes.rec}</span>}
                  </button>
                ))}
              </div>
            </div>
          )}
        </div>

        <div className={sideload && !testflight ? "how split" : "how"} ref={howRef}>
          <h3 className="how-title">{copy.how}</h3>
          {testflight ? (
            <TestFlightPanel copy={copy} platform={platform} onDevice={onDevice} />
          ) : (
            <>
              {/* Sideloads show the steps on the left and the selected mode's card beside them. */}
              <div className="how-grid">
                <ol className={`steps n${steps.length}`} key={`${platform}-${mode}`}>
                  {steps.map((step, i) => (
                    <li className="step" key={i}>
                      <span className="step-n">{i + 1}</span>
                      <h4>{step.t}</h4>
                      <p>{step.b}</p>
                    </li>
                  ))}
                </ol>

                {sideload && mode === "agent" && (
                  <div className="run single">
                    <div className="run-card" ref={promptRef}>
                      <span className="run-icon"><SFSymbol name="sparkles" /></span>
                      <h3>{copy.agent.t}</h3>
                      <p>{copy.agent.b}</p>
                      <div className="agents">
                        <span className="agents-label">{copy.agent.works}</span>
                        {AGENTS.map((agent) => (
                          <a key={agent.name} className="agent-chip" href={agent.href} target="_blank" rel="noreferrer">
                            {(lang === "ja" || lang === "zh-Hant") && agent.cjk ? agent.cjk : agent.name}
                          </a>
                        ))}
                      </div>
                      <p className="code prompt">{agentPrompt(copy, platform)}</p>
                      <CopyButton text={agentPrompt(copy, platform)} copy={copy} flash={autoCopied} note={copy.copiedPrompt} />
                      <p className="run-note">{copy.agent.web}</p>
                    </div>
                  </div>
                )}
                {sideload && mode === "cli" && <TerminalCard copy={copy} platform={platform} />}
                {sideload && mode === "app" && <AppsCard copy={copy} />}
              </div>
            </>
          )}
        </div>

        {testflight && (
          <div className="keep">
            <h3 className="how-title">{copy.tf.keep.t}</h3>
            <div className="keep-stats">
              <div className="stat">
                <span className="stat-value">{copy.tf.keep.days}</span>
                <span className="stat-label">{copy.tf.keep.daysLabel}</span>
              </div>
              <div className="stat">
                <span className="stat-value">{copy.tf.keep.devices}</span>
                <span className="stat-label">{copy.tf.keep.devicesLabel}</span>
              </div>
            </div>
            <p className="keep-body">{copy.tf.keep.b}</p>
          </div>
        )}
        {testflight && platform === "ios" && (
          <div className="keep pro" id="pro">
            <p className="pro-tag">{copy.tf.pro.tag}</p>
            <h3 className="how-title">{copy.tf.pro.t}</h3>
            <div className="keep-stats">
              <div className="stat">
                <span className="stat-value">{copy.tf.pro.life}</span>
                <span className="stat-label">{copy.tf.pro.lifeLabel}</span>
              </div>
              <div className="stat">
                <span className="stat-value">{copy.tf.pro.wait}</span>
                <span className="stat-label">{copy.tf.pro.waitLabel}</span>
              </div>
            </div>
            <p className="keep-body">{copy.tf.pro.b}</p>
            <div className="pro-buy">
              <span className="pro-ifdian">
                <a className="btn-blue" href={IFDIAN_PRO} target="_blank" rel="noreferrer">{copy.tf.pro.ifdian}</a>
                <span className="pro-pay">{copy.tf.pro.pay}</span>
              </span>
              <a className="link-blue" href={BOT} target="_blank" rel="noreferrer">
                {copy.tf.pro.stars} <SFSymbol name="chevron.right" />
              </a>
            </div>
            <ProClaim copy={copy} />
            <p className="pro-after">{copy.tf.pro.after}</p>
          </div>
        )}
        {sideload && !testflight && (
          <div className="keep">
            <h3 className="how-title">{copy.keep.t}</h3>
            <div className="keep-stats">
              <div className="stat">
                <span className="stat-value">{copy.keep.freeTime}</span>
                <span className="stat-label">{copy.keep.free}</span>
              </div>
              <div className="stat">
                <span className="stat-value">{copy.keep.paidTime}</span>
                <span className="stat-label">{copy.keep.paid}</span>
              </div>
            </div>
            <p className="keep-body">
              {copy.keep.b} {copy.keep.tip}
            </p>
            <a className="link-blue" href={INSTALL_GUIDE} target="_blank" rel="noreferrer">
              {copy.guide} <SFSymbol name="chevron.right" />
            </a>
          </div>
        )}
      </div>
    </section>
  );
}

/** The cider commands for a platform, with each comment above its command. */
function commands(copy: InstallCopy, platform: Sideload) {
  const ipa = DOWNLOADS[platform].split("/").pop();
  return [
    [copy.cli.install, "brew tap Muonagi/cider-cli https://github.com/Muonagi/cider-cli", "brew install cider"],
    [copy.cli.login, "cider account login"],
    // cider pairs only over USB; an Apple TV is paired once in Xcode, then cider just finds it.
    platform === "tv" ? [copy.cli.pairTv, "cider device list"] : [copy.cli.pair, "cider device trust"],
    [copy.cli.sign, `cider sign ${ipa} --apple-id --install --refresh`],
  ];
}

function TerminalCard({ copy, platform }: { copy: InstallCopy; platform: Sideload }) {
  const blocks = commands(copy, platform);
  const script = blocks.map(([comment, ...lines]) => [`# ${comment}`, ...lines].join("\n")).join("\n");
  return (
    <div className="run single">
      <div className="run-card">
        <span className="run-icon"><SFSymbol name="terminal" /></span>
        <h3>{copy.cli.t}</h3>
        <p>{copy.cli.b}</p>
        <pre className="code">
          {blocks.map(([comment, ...lines]) => (
            <span key={comment}>
              <span className="cm"># {comment}</span>
              {"\n" + lines.join("\n") + "\n"}
            </span>
          ))}
        </pre>
        <p className="run-note">
          {copy.cli.win}{" "}
          <a href={CIDER} target="_blank" rel="noreferrer">cider</a>
        </p>
        <CopyButton text={script} copy={copy} />
      </div>
    </div>
  );
}

/** TestFlight: the invite's QR code (with the app icon in the middle) beside the steps.
 * On an iPhone or iPad there's nothing to scan, so it shows the steps and the link.
 * iPhone and iPad: the public link is full, so the QR code's place is the claim card (ClaimCard). */
function TestFlightPanel({ copy, platform, onDevice }: { copy: InstallCopy; platform: Sideload; onDevice: boolean }) {
  const claim = platform === "ios";
  const link = TESTFLIGHT[platform];
  return (
    <div className={onDevice && !claim ? "tf-panel here" : "tf-panel"} key={platform}>
      {claim ? (
        <ClaimCard copy={copy} />
      ) : (
        !onDevice && (
          <div className="tf-scan">
            <div className="tf-qr">
              <img className="tf-code" src={`/testflight/${platform}.svg`} alt={link} width={232} height={232} />
              <img className="tf-logo" src="/assets/icon-192.png" alt="" width={52} height={52} />
            </div>
            <p className="tf-scan-title">
              <SFSymbol name="qrcode" />
              {copy.tf.t}
            </p>
            <p className="tf-url">{link.replace("https://", "")}</p>
          </div>
        )
      )}
      <div className="tf-side">
        <ol className="tf-steps">
          {copy.tf.steps[platform].map((step, i) => (
            <li key={i}>
              <span className="step-n">{i + 1}</span>
              <h4>{step.t}</h4>
              <p>{step.b}</p>
            </li>
          ))}
        </ol>
        {onDevice && <p className="tf-here">{copy.tf.here[platform]}</p>}
        <div className="tf-actions">
          {!claim && (
            <a className="btn-blue" href={link} target="_blank" rel="noreferrer">
              {copy.tf.open}
            </a>
          )}
          <a className="link-blue" href={TESTFLIGHT_APP} target="_blank" rel="noreferrer">
            {copy.tf.app} <SFSymbol name="chevron.right" />
          </a>
          {claim && (
            <a className="link-blue" href={BOT} target="_blank" rel="noreferrer">
              {copy.tf.claim.bot} <SFSymbol name="chevron.right" />
            </a>
          )}
        </div>
        {claim && <p className="tf-pro">{copy.tf.claim.pro}</p>}
      </div>
    </div>
  );
}

/** The button under the title asks the claim card to start (it scrolls to it and holds a place). */
const CLAIM_EVENT = "yingxia:tf-claim";
const CLAIM_KEY = "yingxia-tf-claim";

type Claim =
  | { step: "start"; note?: string }
  | { step: "email"; hold: string; expires: number; email?: string; error?: string }
  | { step: "code"; hold: string; expires: number; email: string; error?: string }
  | { step: "done"; email: string };

type Slots = { left: number; total: number; opens: number };

const seconds = () => Math.floor(Date.now() / 1000);

/** The claim in progress survives a reload of the tab (sessionStorage), until its hold runs out. */
function savedClaim(): Claim | null {
  try {
    const value = JSON.parse(sessionStorage.getItem(CLAIM_KEY) ?? "null");
    if (value?.step === "done" || ((value?.step === "email" || value?.step === "code") && value.expires > seconds())) return value;
  } catch {}
  return null;
}
function saveClaim(claim: Claim) {
  try {
    if (claim.step === "start") sessionStorage.removeItem(CLAIM_KEY);
    else sessionStorage.setItem(CLAIM_KEY, JSON.stringify({ ...claim, error: undefined }));
  } catch {}
}

/** The accounts Worker's claim API (Services/accounts src/tfweb.ts). Network trouble reads as error "other". */
async function claimAPI(path: "hold" | "email" | "confirm" | "release", body: object): Promise<any> {
  try {
    const response = await fetch(`${TF_API}/v1/tf/web/${path}`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
    return (await response.json().catch(() => null)) ?? { error: "other" };
  } catch {
    return { error: "other" };
  }
}

const clock = (left: number) => `${Math.floor(left / 60)}:${String(left % 60).padStart(2, "0")}`;
const dayOf = (time: number) => new Date((time + 8 * 3600) * 1000).toISOString().slice(0, 10);

/** iPhone & iPad: today's Yingxia Beta places and Get an invitation, which holds one for 10 minutes while the visitor
 * enters an Apple account, Gmail, Yahoo, QQ Mail or 163 Mail address and the 6-digit code emailed to it; then App Store Connect invites it. */
function ClaimCard({ copy }: { copy: InstallCopy }) {
  const c = copy.tf.claim;
  const [slots, reload] = useSlots(true);
  const [claim, setClaimState] = useState<Claim>({ step: "start" });
  const [busy, setBusy] = useState(false);
  const [now, setNow] = useState(seconds);
  const [email, setEmail] = useState("");
  const [code, setCode] = useState("");
  const card = useRef<HTMLDivElement>(null);
  const setClaim = (next: Claim) => { setClaimState(next); saveClaim(next); };
  const holding = claim.step === "email" || claim.step === "code";
  const full = claim.step === "start" && slots?.left === 0;
  const left = claim.step === "email" || claim.step === "code" ? Math.max(claim.expires - now, 0) : 0;

  useEffect(() => {
    const saved = savedClaim();
    if (!saved) return;
    setClaimState(saved);
    if ((saved.step === "email" || saved.step === "code") && saved.email) setEmail(saved.email);
  }, []);
  useEffect(() => {
    if (!holding && !full) return;
    setNow(seconds());
    const timer = window.setInterval(() => setNow(seconds()), 1000);
    return () => window.clearInterval(timer);
  }, [holding, full]);
  useEffect(() => {
    if (holding && left === 0) { setClaim({ step: "start", note: c.expired }); reload(); }
  }, [holding, left]);

  const say = (answer: any) => {
    const key = (answer?.error in c.err ? answer.error : "other") as keyof typeof c.err;
    return c.err[key].replace("{n}", String(answer?.left ?? "")).replace("{date}", answer?.again ? dayOf(answer.again) : "");
  };
  const focus = (id: string) => requestAnimationFrame(() => document.getElementById(id)?.focus({ preventScroll: true }));

  const start = useCallback(async () => {
    setBusy(true);
    const answer = await claimAPI("hold", {});
    setBusy(false);
    reload(answer);
    if (answer.hold) {
      setClaim({ step: "email", hold: answer.hold, expires: answer.expires });
      setNow(seconds());
      focus("tf-email");
    } else {
      setClaim({ step: "start", note: say(answer) });
    }
  }, [copy]);

  useEffect(() => {
    const go = () => {
      card.current?.scrollIntoView({ behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth", block: "center" });
      if (claim.step === "start" && !busy && !full) void start();
    };
    addEventListener(CLAIM_EVENT, go);
    return () => removeEventListener(CLAIM_EVENT, go);
  }, [claim.step, busy, full, start]);

  const sendCode = async (event?: FormEvent) => {
    event?.preventDefault();
    if (busy || (claim.step !== "email" && claim.step !== "code")) return;
    setBusy(true);
    const answer = await claimAPI("email", { hold: claim.hold, email: email.trim() });
    setBusy(false);
    if (answer.sent) {
      setCode("");
      setClaim({ step: "code", hold: claim.hold, expires: answer.expires, email: answer.sent });
      focus("tf-code");
    } else if (answer.error === "expired") {
      setClaim({ step: "start", note: c.expired });
      reload();
    } else {
      setClaim({ ...claim, error: say(answer) });
    }
  };

  const confirm = async (event: FormEvent) => {
    event.preventDefault();
    if (busy || claim.step !== "code") return;
    setBusy(true);
    const answer = await claimAPI("confirm", { hold: claim.hold, code });
    setBusy(false);
    if (answer.invited || answer.error === "used") setClaim({ step: "done", email: claim.email });
    else if (answer.error === "expired") { setClaim({ step: "start", note: c.expired }); reload(); }
    else setClaim({ ...claim, error: say(answer) });
  };

  const cancel = async () => {
    if (claim.step !== "email" && claim.step !== "code") return;
    const hold = claim.hold;
    setClaim({ step: "start" });
    await claimAPI("release", { hold });
    reload();
  };

  return (
    <div className={`tf-claim tf-claim-${claim.step}`} id="tf-claim" ref={card} aria-live="polite">
      {claim.step === "start" && (
        <>
          <span className="tf-slots-n">{slots ? slots.left : "–"}</span>
          <span className="tf-slots-of">{slots ? `/ ${slots.total}` : " "}</span>
          <span className="tf-slots-label">{copy.tf.slots.left}</span>
          <button type="button" className="btn-blue tf-claim-go" onClick={() => void start()} disabled={busy || full}>
            {c.get}
          </button>
          {full && slots ? (
            <p className="tf-claim-note">{c.opensIn.replace("{time}", wait(slots.opens - now, c.units))}</p>
          ) : (
            claim.note && <p className="tf-claim-note">{claim.note}</p>
          )}
        </>
      )}
      {(claim.step === "email" || claim.step === "code") && (
        <>
          <p className="tf-claim-timer">
            <SFSymbol name="lock" />
            {c.held}
            <b>{clock(left)}</b>
          </p>
          {claim.step === "email" ? (
            <form className="tf-claim-form" onSubmit={sendCode} noValidate>
              <label htmlFor="tf-email">{c.email}</label>
              <input id="tf-email" type="email" inputMode="email" autoComplete="email" autoCapitalize="none" spellCheck={false}
                placeholder="you@icloud.com" value={email} onChange={(event) => setEmail(event.target.value)} />
              <p className="tf-claim-hint">{c.hint}</p>
              {claim.error && <p className="tf-claim-err" role="alert">{claim.error}</p>}
              <button className="btn-blue" type="submit" disabled={busy || !email.includes("@")}>{c.send}</button>
              <button type="button" className="tf-claim-link" onClick={() => void cancel()}>{c.cancel}</button>
            </form>
          ) : (
            <form className="tf-claim-form" onSubmit={confirm} noValidate>
              <p className="tf-claim-sent">{c.sent} <b>{claim.email}</b></p>
              <input id="tf-code" className="tf-claim-code" inputMode="numeric" autoComplete="one-time-code" maxLength={6}
                placeholder="000000" aria-label={c.code} value={code} onChange={(event) => setCode(event.target.value.replace(/\D/g, "").slice(0, 6))} />
              {claim.error && <p className="tf-claim-err" role="alert">{claim.error}</p>}
              <button className="btn-blue" type="submit" disabled={busy || code.length !== 6}>{c.confirm}</button>
              <p className="tf-claim-links">
                <button type="button" className="tf-claim-link" onClick={() => void sendCode()}>{c.resend}</button>
                <button type="button" className="tf-claim-link" onClick={() => setClaim({ step: "email", hold: claim.hold, expires: claim.expires, email: claim.email })}>{c.other}</button>
              </p>
            </form>
          )}
        </>
      )}
      {claim.step === "done" && (
        <>
          <span className="tf-claim-ok"><SFSymbol name="checkmark" /></span>
          <h4 className="tf-claim-title">{c.done}</h4>
          <p className="tf-claim-hint">{c.doneB.replace("{email}", claim.email)}</p>
        </>
      )}
    </div>
  );
}

function wait(seconds: number, [h, m]: [string, string]) {
  const hours = Math.floor(Math.max(seconds, 0) / 3600);
  const minutes = Math.max(Math.ceil((Math.max(seconds, 0) % 3600) / 60), hours ? 0 : 1);
  // Non-breaking spaces: "5 h 49 min" stays on one line.
  return (hours ? `${hours}${h} ${minutes}${m}` : `${minutes}${m}`).replace(/ /g, "\u00a0");
}

/** Today's Yingxia Beta places from the accounts Worker, every minute; null until known (or when it can't be reached).
 * `reload(answer)` takes the counts from a claim API answer, or fetches them when it has none. */
/** The Pro card's Claim Pro (Services/accounts src/proweb.ts): an ifdian order number gives Pro on the page, then the
 * Yingxia Pro invitation goes to an address confirmed with an emailed code, as in ClaimCard. The order number is kept
 * for the tab (sessionStorage), so a reload comes back to the same claim. */
const PRO_KEY = "yingxia-pro-order";

type ProState = {
  pro: boolean;
  gifts: string[];
  testflight: { invite: { email: string; invited: number; changeFrom: number } | null; pending: { email: string; expires: number } | null };
};
type ProView =
  | { step: "order"; error?: string }
  | { step: "email"; state: ProState; change?: boolean; error?: string }
  | { step: "code"; state: ProState; email: string; error?: string }
  | { step: "done"; state: ProState; email: string };

async function proAPI(path: "claim" | "email" | "confirm", body: object): Promise<any> {
  try {
    const response = await fetch(`${TF_API}/v1/pro/web/${path}`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
    return (await response.json().catch(() => null)) ?? { error: "other" };
  } catch {
    return { error: "other" };
  }
}

// The API's errors that read like the Beta claim's.
const SAME_AS_CLAIM: Record<string, string> = { none: "no_code", failed: "mail_failed", not_sent: "apple" };

function ProClaim({ copy }: { copy: InstallCopy }) {
  const p = copy.tf.proClaim;
  const c = copy.tf.claim;
  const [order, setOrder] = useState("");
  const [view, setView] = useState<ProView>({ step: "order" });
  const [email, setEmail] = useState("");
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  const focus = (id: string) => requestAnimationFrame(() => document.getElementById(id)?.focus({ preventScroll: true }));

  const say = (answer: any) => {
    const key = answer?.error as string;
    const own = (p.err as Record<string, string>)[key];
    const claim = (c.err as Record<string, string>)[SAME_AS_CLAIM[key] ?? key];
    return (own ?? claim ?? c.err.other).replace("{n}", String(answer?.left ?? "")).replace("{date}", answer?.changeFrom ? dayOf(answer.changeFrom) : "");
  };
  const opened = (state: ProState): ProView => {
    const pending = state.testflight.pending;
    if (pending && !state.testflight.invite) { setEmail(pending.email); return { step: "code", state, email: pending.email }; }
    return { step: "email", state };
  };

  const claim = async (number: string, quiet = false) => {
    setBusy(true);
    const answer = await proAPI("claim", { order: number });
    setBusy(false);
    if (answer.error) {
      if (quiet) { try { sessionStorage.removeItem(PRO_KEY); } catch {} return; }
      setView({ step: "order", error: say(answer) });
      return;
    }
    try { sessionStorage.setItem(PRO_KEY, number); } catch {}
    setView(opened(answer));
    if (!answer.testflight.invite) focus("pro-email");
  };

  useEffect(() => {
    let saved = "";
    try { saved = sessionStorage.getItem(PRO_KEY) ?? ""; } catch {}
    if (saved) { setOrder(saved); void claim(saved, true); }
  }, []);

  const submitOrder = (event: FormEvent) => {
    event.preventDefault();
    if (!busy) void claim(order.replace(/\s+/g, ""));
  };

  const sendCode = async (event?: FormEvent) => {
    event?.preventDefault();
    if (busy || (view.step !== "email" && view.step !== "code")) return;
    setBusy(true);
    const answer = await proAPI("email", { order: order.replace(/\s+/g, ""), email: email.trim() });
    setBusy(false);
    if (answer.sent) {
      setCode("");
      setView({ step: "code", state: { pro: answer.pro, gifts: answer.gifts, testflight: answer.testflight }, email: answer.sent });
      focus("pro-code");
    } else {
      setView({ ...view, error: say(answer) });
    }
  };

  const confirm = async (event: FormEvent) => {
    event.preventDefault();
    if (busy || view.step !== "code") return;
    setBusy(true);
    const answer = await proAPI("confirm", { order: order.replace(/\s+/g, ""), code });
    setBusy(false);
    if (answer.invited) setView({ step: "done", state: { pro: answer.pro, gifts: answer.gifts, testflight: answer.testflight }, email: answer.invited });
    else setView({ ...view, error: say(answer) });
  };

  const restart = () => {
    try { sessionStorage.removeItem(PRO_KEY); } catch {}
    setOrder("");
    setEmail("");
    setView({ step: "order" });
    focus("pro-order");
  };

  if (view.step === "order") {
    return (
      <div className="pro-claim" aria-live="polite">
        <h4 className="pro-claim-t">{p.t}</h4>
        <p className="tf-claim-hint">{p.b}</p>
        <form className="tf-claim-form" onSubmit={submitOrder} noValidate>
          <label htmlFor="pro-order">{p.order}</label>
          <input id="pro-order" inputMode="numeric" autoComplete="off" spellCheck={false} placeholder="20261201…"
            value={order} onChange={(event) => setOrder(event.target.value.replace(/[^\d\s]/g, "").slice(0, 60))} />
          {view.error && <p className="tf-claim-err" role="alert">{view.error}</p>}
          <button className="btn-blue" type="submit" disabled={busy || order.replace(/\D/g, "").length < 10}>{p.go}</button>
        </form>
      </div>
    );
  }

  const { state } = view;
  const invite = state.testflight.invite;
  const now = seconds();
  return (
    <div className="pro-claim" aria-live="polite">
      {state.pro ? (
        <>
          <span className="tf-claim-ok"><SFSymbol name="checkmark" /></span>
          <h4 className="tf-claim-title">{view.step === "done" ? p.done : p.ok}</h4>
        </>
      ) : (
        <p className="tf-claim-err" role="alert">{p.noPro}</p>
      )}
      {view.step === "done" && <p className="tf-claim-hint pro-claim-big">{p.doneB.replace("{email}", view.email)}</p>}
      {state.pro && view.step === "email" && invite && !view.change && (
        <>
          <p className="tf-claim-hint pro-claim-big">{p.invited.replace("{email}", invite.email)}</p>
          {invite.changeFrom > now ? (
            <p className="tf-claim-hint">{p.changeFrom.replace("{date}", dayOf(invite.changeFrom))}</p>
          ) : (
            <button type="button" className="tf-claim-link" onClick={() => setView({ ...view, change: true })}>{c.other}</button>
          )}
        </>
      )}
      {state.pro && view.step === "email" && (!invite || view.change) && (
        <form className="tf-claim-form" onSubmit={sendCode} noValidate>
          <p className="tf-claim-sent">{p.next}</p>
          <label htmlFor="pro-email">{c.email}</label>
          <input id="pro-email" type="email" inputMode="email" autoComplete="email" autoCapitalize="none" spellCheck={false}
            placeholder="you@icloud.com" value={email} onChange={(event) => setEmail(event.target.value)} />
          <p className="tf-claim-hint">{c.hint}</p>
          {view.error && <p className="tf-claim-err" role="alert">{view.error}</p>}
          <button className="btn-blue" type="submit" disabled={busy || !email.includes("@")}>{c.send}</button>
        </form>
      )}
      {view.step === "code" && (
        <form className="tf-claim-form" onSubmit={confirm} noValidate>
          <p className="tf-claim-sent">{c.sent} <b>{view.email}</b></p>
          <input id="pro-code" className="tf-claim-code" inputMode="numeric" autoComplete="one-time-code" maxLength={6}
            placeholder="000000" aria-label={c.code} value={code} onChange={(event) => setCode(event.target.value.replace(/\D/g, "").slice(0, 6))} />
          {view.error && <p className="tf-claim-err" role="alert">{view.error}</p>}
          <button className="btn-blue" type="submit" disabled={busy || code.length !== 6}>{c.confirm}</button>
          <p className="tf-claim-links">
            <button type="button" className="tf-claim-link" onClick={() => void sendCode()}>{c.resend}</button>
            <button type="button" className="tf-claim-link" onClick={() => setView({ step: "email", state: view.state, change: true })}>{c.other}</button>
          </p>
        </form>
      )}
      {state.gifts.length > 0 && (
        <div className="pro-gifts">
          <p className="tf-claim-hint">{p.gifts.replace("{n}", String(state.gifts.length))}</p>
          <ul>{state.gifts.map((gift) => <li key={gift}><code>{gift}</code></li>)}</ul>
        </div>
      )}
      <button type="button" className="tf-claim-link" onClick={restart}>{p.again}</button>
    </div>
  );
}

function useSlots(on: boolean) {
  const [slots, setSlots] = useState<Slots | null>(null);
  const reload = useCallback((answer?: any) => {
    const take = (value: any) => { if (typeof value?.left === "number") setSlots({ left: value.left, total: value.total, opens: value.opens }); };
    if (typeof answer?.left === "number") return take(answer);
    // no-store: right after a hold or Give the place back, a cached count (max-age 30) would be out of date.
    fetch(TF_SLOTS, { cache: "no-store" })
      .then((response) => (response.ok ? response.json() : null))
      .then(take)
      .catch(() => {});
  }, []);
  useEffect(() => {
    if (!on) return;
    reload();
    const timer = window.setInterval(reload, 60_000);
    return () => window.clearInterval(timer);
  }, [on, reload]);
  return [slots, reload] as const;
}

function AppsCard({ copy }: { copy: InstallCopy }) {
  const apps = [
    { name: "Impactor", href: IMPACTOR, note: copy.apps.impactor },
    { name: "iloader", href: ILOADER, note: copy.apps.iloader },
    { name: "Sideloadly", href: SIDELOADLY, note: copy.apps.sideloadly },
  ];
  return (
    <div className="run single">
      <div className="run-card">
        <span className="run-icon"><SFSymbol name="laptopcomputer.and.iphone" /></span>
        <h3>{copy.apps.t}</h3>
        <p>{copy.apps.b}</p>
        <ul className="apps">
          {apps.map((app) => (
            <li key={app.name}>
              <a href={app.href} target="_blank" rel="noreferrer">
                {app.name} <SFSymbol name="chevron.right" />
              </a>
              <span>{app.note}</span>
            </li>
          ))}
        </ul>
      </div>
    </div>
  );
}

/** Copies on click; `flash` (a timestamp) shows the copied state when something else copied the same text. */
function CopyButton({ text, copy, flash = 0, note }: { text: string; copy: InstallCopy; flash?: number; note?: string }) {
  const [doneAt, setDoneAt] = useState(0);
  useEffect(() => {
    if (flash) setDoneAt(flash);
  }, [flash]);
  useEffect(() => {
    if (!doneAt) return;
    const timer = setTimeout(() => setDoneAt(0), 2500);
    return () => clearTimeout(timer);
  }, [doneAt]);
  const done = doneAt > 0;
  return (
    <div className="copy-row">
      <button
        type="button"
        className={done ? "copy-btn done" : "copy-btn"}
        onClick={async () => {
          await copyText(text);
          setDoneAt(Date.now());
        }}
      >
        <SFSymbol name={done ? "checkmark" : "doc.on.doc"} />
        <span>{done ? copy.copied : copy.copy}</span>
      </button>
      <span className="copy-note" aria-live="polite">
        {done && note ? note : ""}
      </span>
    </div>
  );
}
