package dev.perch.loader

import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.accessibility.AccessibilityNodeInfo
import android.view.animation.AnimationUtils
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import dev.perch.shell.wifi.ConnectAction
import dev.perch.shell.wifi.DeviceInfo
import dev.perch.shell.wifi.InstallIdStore
import dev.perch.shell.wifi.SessionStore
import dev.perch.shell.wifi.confirmConnect
import dev.perch.shell.wifi.connectPrompt
import dev.perch.shell.wifi.newAttemptId
import dev.perch.shell.wifi.pair
import java.io.File
import java.security.SecureRandom

/**
 * Opens `perch://connect?host=..&port=..&code=..` (the QR code of `perch
 * serve`, or its landing page's "Open <app>" button).
 *
 * Any app or web page can open such a link, so opening it never pairs: a sheet
 * in the dev menu's style asks first ([connectPrompt]), and only its Connect
 * button pairs ([confirmConnect], off the main thread) and starts the app
 * afresh. Cancel, back and a tap outside close it. Taps are ignored while
 * another window covers the sheet. Never logs the token.
 */
class PerchConnectActivity : Activity() {
    private var dialog: Dialog? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val link = intent?.dataString
        live = this
        // A configuration change (rotation) while a pairing runs, or after it
        // failed: show that again instead of asking anew.
        val flight = pending
        if (flight != null && flight.link == link) {
            val error = flight.error
            if (error != null) showError(error) else showPrompt(flight.prompt, link, connecting = true)
            return
        }
        when (val action = connectPrompt(link)) {
            is ConnectAction.Prompt -> showPrompt(action, link, connecting = false)
            is ConnectAction.ShowError -> showError(action.message)
            else -> finish()
        }
    }

    override fun onDestroy() {
        if (live === this) live = null
        if (isFinishing) pending = null
        dialog?.setOnDismissListener(null)
        dialog?.dismiss()
        dialog = null
        super.onDestroy()
    }

    // -- the two sheets --------------------------------------------------------

    /** "Connect <app> to perch serve?" with the address, Connect and Cancel. */
    private fun showPrompt(prompt: ConnectAction.Prompt, link: String?, connecting: Boolean) {
        val label = applicationInfo.loadLabel(packageManager).toString().ifEmpty { "this app" }
        val address = "${prompt.host}:${prompt.port}"
        sheet("Connect $label to perch serve?") { content ->
            content.addView(addressCard(address), block(top = 0))
            content.addView(note("Only connect to your own computer."), block(top = 14))

            val spinner = ProgressBar(this).apply {
                isIndeterminate = true
                visibility = View.GONE
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }
            val connectText = buttonText("Connect")
            val connect = button(connectText, primary = true, leading = spinner)
            val cancel = button(buttonText("Cancel"), primary = false)

            fun busy() {
                // One pairing per sheet; it cannot be called back, so nothing
                // here dismisses the sheet while it runs.
                connect.isEnabled = false
                cancel.isEnabled = false
                cancel.alpha = 0.4f
                spinner.indeterminateTintList = ColorStateList.valueOf(color("perch_sheet_surface"))
                spinner.visibility = View.VISIBLE
                connectText.text = "Connecting…"
                connect.contentDescription = "Connecting"
            }
            connect.setOnClickListener {
                if (!connect.isEnabled || pending != null) return@setOnClickListener
                busy()
                pairWith(prompt, link)
            }
            cancel.setOnClickListener { if (pending == null) finish() }
            if (connecting) busy()

            content.addView(connect, block(top = 18, height = 52))
            content.addView(cancel, block(top = 10, height = 52))
        }
    }

    /** The message, and Close. */
    private fun showError(message: String) {
        sheet("Could not connect") { content ->
            val text = note(message).apply {
                setTextColor(color("perch_danger"))
                background = drawable("perch_card_danger_bg")
                setPadding(dp(16), dp(16), dp(16), dp(16))
                gravity = Gravity.START
                accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_ASSERTIVE
            }
            content.addView(text, block(top = 0))
            val close = button(buttonText("Close"), primary = false)
            close.setOnClickListener { finish() }
            content.addView(close, block(top = 18, height = 52))
        }
    }

    // -- pairing ---------------------------------------------------------------

    private fun pairWith(prompt: ConnectAction.Prompt, link: String?) {
        val flight = Flight(link, prompt)
        pending = flight
        val app = applicationContext
        val root = File(filesDir, "perch")
        val version = PerchProjectApp.versionName(this) ?: ""
        Thread({
            val action = confirmConnect(prompt, SessionStore(root)) { target ->
                val device = DeviceInfo(
                    Build.MODEL ?: "Android",
                    Build.VERSION.SDK_INT,
                    version,
                    installId = InstallIdStore(root).get(),
                )
                pair(target.host, target.port, target.code, device, newAttemptId(SecureRandom()))
            }
            Handler(Looper.getMainLooper()).post { deliver(app, flight, action) }
        }, "perch-pair").start()
    }

    // -- the sheet -------------------------------------------------------------

    /** The dev menu's sheet: scrim, handle, the mark, [title], then [fill]. */
    private fun sheet(title: String, fill: (LinearLayout) -> Unit) {
        try {
            dialog?.setOnDismissListener(null)
            dialog?.dismiss()
            val dialog = Dialog(this, id("perch_sheet_dialog", "style"))
            this.dialog = dialog

            val root = FrameLayout(this).apply {
                setBackgroundColor(color("perch_scrim"))
                filterTouchesWhenObscured = true
                isClickable = true
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                setOnClickListener { if (!busy()) finish() }
            }
            val sheet = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                background = drawable("perch_sheet_bg")
                isClickable = true
                filterTouchesWhenObscured = true
                setPadding(dp(12), 0, dp(12), dp(16))
                if (Build.VERSION.SDK_INT >= 28) accessibilityPaneTitle = title
            }
            val handle = View(this).apply {
                background = drawable("perch_handle")
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }
            sheet.addView(
                handle,
                LinearLayout.LayoutParams(dp(40), dp(4)).apply {
                    gravity = Gravity.CENTER_HORIZONTAL
                    topMargin = dp(10)
                },
            )
            sheet.addView(header(title), block(top = 0))
            fill(sheet)

            val scroll = ScrollView(this).apply {
                addView(sheet)
                isVerticalScrollBarEnabled = false
            }
            val widthDp = resources.configuration.screenWidthDp
            root.addView(
                scroll,
                FrameLayout.LayoutParams(
                    if (widthDp > MAX_WIDTH_DP) dp(MAX_WIDTH_DP) else ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL,
                ),
            )
            dialog.setContentView(root)
            dialog.setOnKeyListener { _, keyCode, event ->
                if (keyCode != KeyEvent.KEYCODE_BACK) return@setOnKeyListener false
                if (event.action == KeyEvent.ACTION_UP && !busy()) finish()
                true
            }
            dialog.setOnDismissListener { finish() }
            configureWindow(dialog, root, sheet)
            dialog.show()
            root.startAnimation(AnimationUtils.loadAnimation(this, id("perch_scrim_in", "anim")))
            scroll.startAnimation(AnimationUtils.loadAnimation(this, id("perch_sheet_in", "anim")))
        } catch (e: RuntimeException) {
            // Without a sheet there is no consent, so nothing pairs.
            Log.w(TAG, "Could not show the connect sheet", e)
            finish()
        }
    }

    private fun busy(): Boolean = pending?.let { it.error == null } == true

    private fun configureWindow(dialog: Dialog, root: View, sheet: View) {
        val window = dialog.window ?: return
        window.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        if (Build.VERSION.SDK_INT >= 30) {
            edgeToEdge(dialog, root, sheet)
        } else {
            @Suppress("DEPRECATION")
            window.navigationBarColor = color("perch_sheet_surface")
        }
    }

    @Suppress("DEPRECATION")
    private fun edgeToEdge(dialog: Dialog, root: View, sheet: View) {
        if (Build.VERSION.SDK_INT < 30) return
        val window = dialog.window ?: return
        window.setDecorFitsSystemWindows(false)
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        window.isNavigationBarContrastEnforced = false
        window.insetsController?.setSystemBarsAppearance(
            0,
            WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS or
                WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS,
        )
        val base = sheet.paddingBottom
        root.setOnApplyWindowInsetsListener { _, insets ->
            if (Build.VERSION.SDK_INT >= 30) {
                val bars = insets.getInsets(WindowInsets.Type.systemBars())
                sheet.setPadding(sheet.paddingLeft, sheet.paddingTop, sheet.paddingRight, base + bars.bottom)
            }
            insets
        }
    }

    // -- the pieces ------------------------------------------------------------

    private fun header(title: String): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(4), dp(16), dp(4), dp(18))
        }
        val disc = FrameLayout(this).apply {
            background = drawable("perch_disc")
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        val mark = ImageView(this).apply {
            setImageResource(id("perch_ic_launcher_foreground", "drawable"))
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        // 91dp of the 108dp mark fills the 56dp disc, as in the dev menu.
        disc.addView(mark, FrameLayout.LayoutParams(dp(91), dp(91), Gravity.CENTER))
        row.addView(disc, LinearLayout.LayoutParams(dp(56), dp(56)))

        val texts = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        texts.addView(label("Perch", 12f, "perch_muted", medium = true).apply { letterSpacing = 0.2f })
        texts.addView(
            label(title, 19f, "perch_off_white", medium = true).apply {
                if (Build.VERSION.SDK_INT >= 28) isAccessibilityHeading = true
            },
        )
        row.addView(
            texts,
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = dp(14) },
        )
        return row
    }

    /** The computer's address, plainly. */
    private fun addressCard(address: String): View {
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = drawable("perch_card_bg")
            minimumHeight = dp(68)
            setPadding(dp(14), dp(12), dp(14), dp(12))
        }
        val badge = FrameLayout(this).apply { background = drawable("perch_icon_bg") }
        val icon = ImageView(this).apply {
            setImageResource(id("perch_ic_lucide_wifi", "drawable"))
            imageTintList = ColorStateList.valueOf(color("perch_off_white"))
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        badge.addView(icon, FrameLayout.LayoutParams(dp(22), dp(22), Gravity.CENTER))
        card.addView(badge, LinearLayout.LayoutParams(dp(44), dp(44)))
        val texts = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        texts.addView(label("Computer", 13f, "perch_muted"))
        texts.addView(label(address, 18f, "perch_off_white", medium = true))
        card.addView(
            texts,
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = dp(14) },
        )
        return card
    }

    private fun label(value: String, size: Float, colorName: String, medium: Boolean = false) =
        TextView(this).apply {
            text = value
            setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
            setTextColor(color(colorName))
            if (medium) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        }

    private fun note(value: String) = label(value, 13f, "perch_muted").apply {
        gravity = Gravity.CENTER_HORIZONTAL
    }

    private fun buttonText(value: String) = label(value, 16f, "perch_off_white", medium = true).apply {
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    /** A 52dp pill: filled off-white (primary) or outlined. */
    private fun button(text: TextView, primary: Boolean, leading: View? = null): LinearLayout {
        val pill = GradientDrawable().apply {
            cornerRadius = dp(26).toFloat()
            if (primary) {
                setColor(color("perch_off_white"))
            } else {
                setColor(Color.TRANSPARENT)
                setStroke(dp(1), color("perch_handle"))
            }
        }
        val mask = GradientDrawable().apply {
            cornerRadius = dp(26).toFloat()
            setColor(Color.WHITE)
        }
        val ripple = if (primary) 0x221B1F2A else color("perch_row_ripple")
        if (primary) text.setTextColor(color("perch_sheet_surface"))
        return LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            background = RippleDrawable(ColorStateList.valueOf(ripple), pill, mask)
            isClickable = true
            isFocusable = true
            filterTouchesWhenObscured = true
            contentDescription = text.text
            accessibilityDelegate = object : View.AccessibilityDelegate() {
                override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                    super.onInitializeAccessibilityNodeInfo(host, info)
                    info.className = "android.widget.Button"
                }
            }
            if (leading != null) {
                addView(leading, LinearLayout.LayoutParams(dp(18), dp(18)).apply { marginEnd = dp(10) })
            }
            addView(text)
        }
    }

    private fun block(top: Int, height: Int? = null) = LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT,
        if (height == null) ViewGroup.LayoutParams.WRAP_CONTENT else dp(height),
    ).apply { topMargin = dp(top) }

    // -- resources -------------------------------------------------------------

    // The app's resource class differs per app: look the perch_ names up.
    private fun id(name: String, type: String): Int {
        val found = resources.getIdentifier(name, type, packageName)
        check(found != 0) { "Missing Perch resource $type/$name" }
        return found
    }

    @Suppress("DEPRECATION")
    private fun color(name: String): Int {
        val resource = id(name, "color")
        return if (Build.VERSION.SDK_INT >= 23) getColor(resource) else resources.getColor(resource)
    }

    @Suppress("DEPRECATION")
    private fun drawable(name: String): Drawable = resources.getDrawable(id(name, "drawable"), theme)

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density + 0.5f).toInt()

    /** A pairing that outlives a recreated activity. */
    private class Flight(val link: String?, val prompt: ConnectAction.Prompt) {
        var error: String? = null
    }

    private companion object {
        const val TAG = "Perch"
        const val MAX_WIDTH_DP = 520

        // Main thread only.
        var live: PerchConnectActivity? = null
        var pending: Flight? = null

        /** The pairing's answer, to whichever activity is there now. */
        fun deliver(app: Context, flight: Flight, action: ConnectAction) {
            val activity = live?.takeUnless { it.isFinishing }
            when (action) {
                is ConnectAction.Restart -> {
                    pending = null
                    Log.i(TAG, "Paired with ${action.serverName}")
                    Toast.makeText(app, "Connected to ${action.serverName}", Toast.LENGTH_SHORT).show()
                    // Gone (the user left): Android blocks a start from the
                    // background; the next launch uses the saved pairing.
                    if (activity != null) PerchProjectApp.restart(activity)
                }
                is ConnectAction.ShowError -> {
                    Log.i(TAG, "Pairing failed: ${action.message}")
                    if (activity != null) {
                        flight.error = action.message
                        activity.showError(action.message)
                    } else {
                        pending = null
                        Toast.makeText(app, action.message, Toast.LENGTH_LONG).show()
                    }
                }
                else -> {
                    pending = null
                    activity?.finish()
                }
            }
        }
    }
}
