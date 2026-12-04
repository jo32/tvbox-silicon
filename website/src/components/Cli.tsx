import { useState } from "react";
import { useI18n } from "../i18n/I18nProvider";
import { CLI, type CliOS } from "../i18n/cli-strings";
import { INSTALL } from "../i18n/install-strings";
import { AGENTS, CLI_GUIDE, CLI_INSTALL, CLI_RELEASES, CLI_SKILL } from "./controls";
import { CopyButton } from "./Install";
import { Reveal } from "./Reveal";
import { SFSymbol } from "./SFSymbol";

const OSES: CliOS[] = ["unix", "windows"];

/** Text with `code` spans, which never break inside (a flag like --type py split as "--" / "type py"). */
function withCode(text: string) {
  return text.split("`").map((part, i) => (i % 2 ? <code key={i} className="cli-inline">{part}</code> : part));
}

/** The Yingxia CLI for source developers: four steps beside the install and AI agent cards. */
export function Cli() {
  const { lang } = useI18n();
  const copy = CLI[lang];
  const install = INSTALL[lang];
  const [os, setOs] = useState<CliOS>("unix");
  const prompt = copy.agent.prompt.replace("{skill}", CLI_SKILL);

  return (
    <section className="section cli" id="cli">
      <Reveal>
        <h2 className="headline small">
          <span className="sans">{copy.l1}</span>
          <span className="serif">{copy.l2}</span>
        </h2>
      </Reveal>
      <Reveal as="p" className="lead">
        {copy.sub}
      </Reveal>

      <Reveal className="how split">
        <div className="how-grid">
          <ol className="steps">
            {copy.steps.map((step, i) => (
              <li className="step" key={i}>
                <span className="step-n">{i + 1}</span>
                <h4>{step.t}</h4>
                <p>{withCode(step.b)}</p>
                <code className="cli-cmd">{step.cmd}</code>
              </li>
            ))}
          </ol>

          <div className="run single cli-run">
            <div className="run-card">
              <span className="run-icon"><SFSymbol name="terminal" /></span>
              <h3>{copy.install.t}</h3>
              <p>{copy.install.b}</p>
              <div className="modes cli-os" role="radiogroup" aria-label={copy.install.t}>
                {OSES.map((id) => (
                  <button key={id} type="button" role="radio" aria-checked={os === id} className={os === id ? "mode on" : "mode"} onClick={() => setOs(id)}>
                    {copy.install.os[id]}
                  </button>
                ))}
              </div>
              <pre className="code cli-install">{CLI_INSTALL[os]}</pre>
              <CopyButton text={CLI_INSTALL[os]} copy={install} />
              <p className="run-note">
                <a href={CLI_RELEASES} target="_blank" rel="noreferrer">{copy.install.releases}</a>
                {" · "}
                <a href={CLI_GUIDE} target="_blank" rel="noreferrer">{copy.install.guide}</a>
              </p>
            </div>

            <div className="run-card">
              <span className="run-icon"><SFSymbol name="sparkles" /></span>
              <h3>{copy.agent.t}</h3>
              <p>{copy.agent.b}</p>
              <div className="agents">
                <span className="agents-label">{install.agent.works}</span>
                {AGENTS.map((agent) => (
                  <a key={agent.name} className="agent-chip" href={agent.href} target="_blank" rel="noreferrer">
                    {(lang === "ja" || lang === "zh-Hant") && agent.cjk ? agent.cjk : agent.name}
                  </a>
                ))}
              </div>
              <p className="code prompt">{prompt}</p>
              <CopyButton text={prompt} copy={install} />
            </div>
          </div>
        </div>
      </Reveal>
    </section>
  );
}
