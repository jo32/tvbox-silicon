package android.os;

import java.util.Locale;

/** Minimal LocaleList: keiyoushi extensions read the device locale through it. */
public final class LocaleList {
    private final Locale[] locales;

    public LocaleList(Locale... locales) {
        this.locales = locales == null || locales.length == 0
            ? new Locale[] { Locale.getDefault() } : locales.clone();
    }

    public static LocaleList getDefault() { return new LocaleList(Locale.getDefault()); }

    public static LocaleList getAdjustedDefault() { return getDefault(); }

    public static LocaleList forLanguageTags(String tags) {
        if (tags == null || tags.isBlank()) return getDefault();
        String[] parts = tags.split(",");
        Locale[] result = new Locale[parts.length];
        for (int i = 0; i < parts.length; i++) result[i] = Locale.forLanguageTag(parts[i].trim());
        return new LocaleList(result);
    }

    public Locale get(int index) { return index >= 0 && index < locales.length ? locales[index] : null; }

    public int size() { return locales.length; }

    public boolean isEmpty() { return locales.length == 0; }

    public String toLanguageTags() {
        StringBuilder tags = new StringBuilder();
        for (Locale locale : locales) {
            if (tags.length() > 0) tags.append(',');
            tags.append(locale.toLanguageTag());
        }
        return tags.toString();
    }

    public Locale getFirstMatch(String[] supportedLocales) {
        if (supportedLocales != null) {
            for (Locale locale : locales) {
                for (String supported : supportedLocales) {
                    if (locale.toLanguageTag().equalsIgnoreCase(supported)
                        || locale.getLanguage().equalsIgnoreCase(supported)) return locale;
                }
            }
        }
        return locales[0];
    }

    @Override public String toString() { return "[" + toLanguageTags() + "]"; }
}
