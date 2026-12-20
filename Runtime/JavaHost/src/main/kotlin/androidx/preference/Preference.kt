package androidx.preference

import android.content.Context
import android.content.SharedPreferences
import android.widget.EditText

/**
 * Minimal AndroidX Preference surface for ConfigurableSource screens. There is no
 * view hierarchy: a screen is a list of definitions whose values live in the
 * source's SharedPreferences ("source_<id>"). Adding a preference with a
 * defaultValue writes that default when no value is stored yet and backfills the
 * preference's own state from the stored value, as AndroidX does on inflation.
 */
open class Preference(val context: Context) {
    var key: String? = null
    var title: CharSequence? = null
    var summary: CharSequence? = null
    var defaultValue: Any? = null
    var isEnabled: Boolean = true
    var isVisible: Boolean = true
    var order: Int = 0
    var isPersistent: Boolean = true
    var iconSpaceReserved: Boolean = true
    var onPreferenceChangeListener: OnPreferenceChangeListener? = null
    var onPreferenceClickListener: OnPreferenceClickListener? = null

    var sharedPreferences: SharedPreferences? = null
        internal set

    interface OnPreferenceChangeListener {
        fun onPreferenceChange(preference: Preference, newValue: Any?): Boolean
    }

    interface OnPreferenceClickListener {
        fun onPreferenceClick(preference: Preference): Boolean
    }

    open fun callChangeListener(newValue: Any?): Boolean =
        onPreferenceChangeListener?.onPreferenceChange(this, newValue) ?: true

    open fun onSetInitialValue(defaultValue: Any?) {}

    protected fun persistString(value: String?): Boolean {
        val prefs = sharedPreferences ?: return false
        val key = key ?: return false
        if (!isPersistent) return false
        prefs.edit().putString(key, value).apply()
        return true
    }

    protected fun persistBoolean(value: Boolean): Boolean {
        val prefs = sharedPreferences ?: return false
        val key = key ?: return false
        if (!isPersistent) return false
        prefs.edit().putBoolean(key, value).apply()
        return true
    }

    protected fun persistInt(value: Int): Boolean {
        val prefs = sharedPreferences ?: return false
        val key = key ?: return false
        if (!isPersistent) return false
        prefs.edit().putInt(key, value).apply()
        return true
    }

    protected fun persistStringSet(values: Set<String>?): Boolean {
        val prefs = sharedPreferences ?: return false
        val key = key ?: return false
        if (!isPersistent) return false
        prefs.edit().putStringSet(key, values).apply()
        return true
    }

    protected fun getPersistedString(defaultReturnValue: String?): String? {
        val prefs = sharedPreferences ?: return defaultReturnValue
        val key = key ?: return defaultReturnValue
        return if (isPersistent) prefs.getString(key, defaultReturnValue) else defaultReturnValue
    }

    protected fun getPersistedBoolean(defaultReturnValue: Boolean): Boolean {
        val prefs = sharedPreferences ?: return defaultReturnValue
        val key = key ?: return defaultReturnValue
        return if (isPersistent) prefs.getBoolean(key, defaultReturnValue) else defaultReturnValue
    }

    protected fun getPersistedInt(defaultReturnValue: Int): Int {
        val prefs = sharedPreferences ?: return defaultReturnValue
        val key = key ?: return defaultReturnValue
        return if (isPersistent) prefs.getInt(key, defaultReturnValue) else defaultReturnValue
    }

    protected fun getPersistedStringSet(defaultReturnValue: Set<String>?): Set<String>? {
        val prefs = sharedPreferences ?: return defaultReturnValue
        val key = key ?: return defaultReturnValue
        return if (isPersistent) prefs.getStringSet(key, defaultReturnValue) else defaultReturnValue
    }

    /** Writes [defaultValue] to the store when nothing is stored for this key yet. */
    internal fun applyDefaultValue() {
        val prefs = sharedPreferences ?: return
        val key = key ?: return
        val value = defaultValue ?: return
        if (!isPersistent || prefs.contains(key)) return
        val editor = prefs.edit()
        when (value) {
            is Boolean -> editor.putBoolean(key, value)
            is String -> editor.putString(key, value)
            is Int -> editor.putInt(key, value)
            is Long -> editor.putLong(key, value)
            is Float -> editor.putFloat(key, value)
            is Set<*> -> editor.putStringSet(key, value.filterIsInstance<String>().toSet())
            else -> editor.putString(key, value.toString())
        }
        editor.apply()
    }
}

open class PreferenceGroup(context: Context) : Preference(context) {
    private val children = mutableListOf<Preference>()

    val preferenceCount: Int get() = children.size

    fun getPreference(index: Int): Preference = children[index]

    fun getPreferences(): List<Preference> = children.toList()

    open fun addPreference(preference: Preference): Boolean {
        preference.sharedPreferences = sharedPreferences
        if (preference is PreferenceGroup && preference.sharedPreferences == null) {
            preference.sharedPreferences = sharedPreferences
        }
        preference.applyDefaultValue()
        preference.onSetInitialValue(preference.defaultValue)
        children.add(preference)
        return true
    }

    fun removePreference(preference: Preference): Boolean = children.remove(preference)

    fun removeAll() = children.clear()

    @Suppress("UNCHECKED_CAST")
    fun <T : Preference> findPreference(key: CharSequence): T? {
        for (child in children) {
            if (child.key == key.toString()) return child as T
            if (child is PreferenceGroup) child.findPreference<T>(key)?.let { return it }
        }
        return null
    }
}

class PreferenceScreen(context: Context) : PreferenceGroup(context) {
    constructor(context: Context, prefs: SharedPreferences) : this(context) {
        sharedPreferences = prefs
    }
}

class PreferenceCategory(context: Context) : PreferenceGroup(context)

open class DialogPreference(context: Context) : Preference(context) {
    var dialogTitle: CharSequence? = null
    var dialogMessage: CharSequence? = null
    var positiveButtonText: CharSequence? = null
    var negativeButtonText: CharSequence? = null
    var dialogIcon: Any? = null
}

class EditTextPreference(context: Context) : DialogPreference(context) {
    interface OnBindEditTextListener {
        fun onBindEditText(editText: EditText)
    }

    var onBindEditTextListener: OnBindEditTextListener? = null

    var text: String? = null
        set(value) {
            val changed = field != value
            field = value
            if (changed) persistString(value)
        }

    override fun onSetInitialValue(defaultValue: Any?) {
        text = getPersistedString(defaultValue as? String)
    }
}

open class ListPreference(context: Context) : DialogPreference(context) {
    var entries: Array<CharSequence>? = null
    var entryValues: Array<CharSequence>? = null

    var value: String? = null
        set(value) {
            val changed = field != value
            field = value
            if (changed) persistString(value)
        }

    fun findIndexOfValue(value: String?): Int =
        entryValues?.indexOfFirst { it.toString() == value } ?: -1

    val entry: CharSequence?
        get() {
            val index = findIndexOfValue(value)
            return if (index >= 0) entries?.getOrNull(index) else null
        }

    fun setValueIndex(index: Int) {
        value = entryValues?.getOrNull(index)?.toString()
    }

    override fun onSetInitialValue(defaultValue: Any?) {
        value = getPersistedString(defaultValue as? String)
    }
}

class MultiSelectListPreference(context: Context) : DialogPreference(context) {
    var entries: Array<CharSequence>? = null
    var entryValues: Array<CharSequence>? = null

    var values: Set<String> = emptySet()
        set(value) {
            val changed = field != value
            field = value
            if (changed) persistStringSet(value)
        }

    @Suppress("UNCHECKED_CAST")
    override fun onSetInitialValue(defaultValue: Any?) {
        values = getPersistedStringSet(defaultValue as? Set<String>) ?: emptySet()
    }
}

open class TwoStatePreference(context: Context) : Preference(context) {
    var summaryOn: CharSequence? = null
    var summaryOff: CharSequence? = null

    var isChecked: Boolean = false
        set(value) {
            val changed = field != value
            field = value
            if (changed) persistBoolean(value)
        }

    override fun onSetInitialValue(defaultValue: Any?) {
        isChecked = getPersistedBoolean(defaultValue as? Boolean ?: false)
    }
}

class CheckBoxPreference(context: Context) : TwoStatePreference(context)

class SwitchPreferenceCompat(context: Context) : TwoStatePreference(context)

class SeekBarPreference(context: Context) : Preference(context) {
    var min: Int = 0
    var max: Int = 100
    var showSeekBarValue: Boolean = false
    var updatesContinuously: Boolean = false
    var seekBarIncrement: Int = 0

    var value: Int = 0
        set(value) {
            val changed = field != value
            field = value
            if (changed) persistInt(value)
        }

    override fun onSetInitialValue(defaultValue: Any?) {
        value = getPersistedInt(defaultValue as? Int ?: 0)
    }
}
