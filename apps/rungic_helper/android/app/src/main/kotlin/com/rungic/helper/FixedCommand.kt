package com.rungic.helper

import org.json.JSONObject
import java.time.Instant
import java.time.format.DateTimeParseException

/**
 * Everything the helper ever runs through its adb session to this phone, as whole command lines
 * fixed at build time. The session is a shell; this list is what keeps it from being a general
 * one: nothing from outside (the user, an intent, the network) is ever put into a command line,
 * and nothing else in the app opens an adb stream (SelfAdb.run and SelfAdb.upload take only these).
 *
 * Each line ends by printing `exit=<status>`, since the plain `shell:` service does not report
 * the exit status (CommandResult.parse reads it back).
 */
enum class FixedCommand(val line: String) {
    /** Lets the helper switch wireless debugging on and off itself (Settings.Global adb_wifi_enabled). */
    GRANT_SECURE_SETTINGS("pm grant $PACKAGE $WRITE_SECURE_SETTINGS"),
    /** 停止并撤销 takes the grant back before the last step below. */
    REVOKE_SECURE_SETTINGS("pm revoke $PACKAGE $WRITE_SECURE_SETTINGS"),
    /** The services APK's SHA-256 on the phone; empty output when there is none. */
    SERVICES_APK_SHA256("sha256sum ${RungicServices.APK} 2>/dev/null | cut -d' ' -f1"),
    SERVICES_START("${RungicServices.LAUNCHER} start wireless ${RungicServices.STARTER}"),
    SERVICES_STATUS("${RungicServices.LAUNCHER} status"),
    SERVICES_STOP("${RungicServices.LAUNCHER} stop"),
    /** Exit 0 while the launcher keeps them enabled: its start makes the file, its stop deletes it
     * (docs/126 §4 文件); still there with no services means they crashed. */
    SERVICES_ENABLED("test -e ${RungicServices.DIR}/enabled"),
    /** Prints the services' token (docs/126 §10 A): for when the launcher's hand-over on start did
     * not reach the helper (it was not running then). The output is never logged. */
    SERVICES_TOKEN("${RungicServices.LAUNCHER} token"),
    /** The last command of 停止并撤销: shell may write the setting after the grant is gone. */
    WIRELESS_DEBUGGING_OFF("settings put global adb_wifi_enabled 0");

    /** The adb service string: the line, then its exit status. */
    val destination: String get() = "shell:$line; echo exit=\$?"
}

/**
 * The one command that reads data: the helper's copy of the services APK (an asset of this APK,
 * [ServicesApk]), streamed to its stdin through adb's `exec:` service, the way `adb install`
 * streams an APK to `cmd package install`. It takes exactly the APK's size, checks the SHA-256
 * both fixed at build time, and only then renames it over [RungicServices.APK] (the wired host
 * does the same with its own temporary name), so a half-written file is never started.
 */
enum class FixedUpload(val line: String) {
    SERVICES_APK(
        "mkdir -p -m 700 ${RungicServices.DIR} && head -c ${BuildConfig.SERVICES_APK_SIZE} > ${RungicServices.APK_UPLOAD} && " +
            "[ \"\$(sha256sum < ${RungicServices.APK_UPLOAD} | cut -d' ' -f1)\" = ${BuildConfig.SERVICES_APK_SHA256} ] && " +
            "mv -f ${RungicServices.APK_UPLOAD} ${RungicServices.APK} || { rm -f ${RungicServices.APK_UPLOAD}; false; }"
    );

    val destination: String get() = "exec:$line; echo exit=\$?"
}

const val PACKAGE = "com.rungic.helper"
const val WRITE_SECURE_SETTINGS = "android.permission.WRITE_SECURE_SETTINGS"

/** What a fixed command printed, and its exit status (null when the line never got to print it). */
data class CommandResult(val output: String, val exitStatus: Int?) {
    val ok: Boolean get() = exitStatus == 0

    companion object {
        private val EXIT = Regex("""(?:^|\n)exit=(\d+)\s*$""")

        fun parse(raw: String): CommandResult {
            val match = EXIT.find(raw) ?: return CommandResult(raw.trimEnd(), null)
            return CommandResult(raw.substring(0, match.range.first).trimEnd(), match.groupValues[1].toInt())
        }
    }
}

/**
 * The 本机服务's launcher (job "services", docs/126 §4): one command for start, status and stop,
 * run from Rungic's APK. Every starter uses the same APK path on the phone (coordinator
 * 2026-12-23): a start from another path stops the running services first. It lies in the
 * launcher's own directory (0700, docs/126 §4 文件), made here as the launcher makes it when the
 * helper is the first to put the APK there.
 */
internal object RungicServices {
    const val DIR = "/data/local/tmp/rungic"
    const val APK = "$DIR/services.apk"
    const val APK_UPLOAD = "$APK.helper"
    const val LAUNCHER = "CLASSPATH=$APK app_process / com.rungic.services.Launcher"
    /** How the helper names itself to the launcher (`status` shows it as the starter). */
    const val STARTER = "rungic-helper"
    /** The 本机服务's ports on 127.0.0.1: calls, device, clipboard, screen (docs/126 §3). */
    val PORTS = listOf(24860, 24861, 24862, 24863)
}

/**
 * The launcher's answer to start, status or stop: its exit status (0 for status: every service
 * answers; 4: never started) and its one JSON line (docs/126 §4).
 */
data class ServicesStatus(
    val exitStatus: Int?,
    val running: Boolean,
    val grant: String? = null,
    val starter: String? = null,
    val since: Long? = null,
    val apk: String? = null,
) {
    /** For status: the supervisor runs and every service answered. */
    val answering: Boolean get() = exitStatus == 0 && running

    companion object {
        fun parse(result: CommandResult): ServicesStatus {
            val line = result.output.lineSequence().lastOrNull { it.startsWith("{") }
            val json = line?.let { runCatching { JSONObject(it) }.getOrNull() }
                ?: return ServicesStatus(result.exitStatus, running = false)
            return ServicesStatus(
                exitStatus = result.exitStatus,
                running = json.optBoolean("running", false),
                grant = json.optString("grant").ifEmpty { null },
                starter = json.optString("starter").ifEmpty { null },
                since = json.optString("since").ifEmpty { null }?.let(::instant),
                apk = json.optString("apk").ifEmpty { null },
            )
        }

        private fun instant(text: String): Long? = try {
            Instant.parse(text).toEpochMilli()
        } catch (e: DateTimeParseException) {
            null
        }
    }
}
