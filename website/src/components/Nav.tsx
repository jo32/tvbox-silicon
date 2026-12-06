import { useI18n } from "../i18n/I18nProvider";
import { CLI } from "../i18n/cli-strings";
import { INSTALL } from "../i18n/install-strings";
import { Brand, DownloadButton, GitHubLink, LanguageSelect } from "./controls";

export function Nav() {
  const { t, lang } = useI18n();
  return (
    <header className="nav">
      <div className="nav-inner">
        <Brand />
        <nav className="nav-links">
          <a href="#features">{t("nav.features")}</a>
          <a href="#install">{INSTALL[lang].nav}</a>
          <a href="#faq">{t("nav.faq")}</a>
          <a href="#cli">{CLI[lang].nav}</a>
        </nav>
        <div className="nav-actions">
          <GitHubLink />
          <LanguageSelect />
          <DownloadButton small />
        </div>
      </div>
    </header>
  );
}
