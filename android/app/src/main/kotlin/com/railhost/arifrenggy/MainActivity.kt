package com.railhost.arifrenggy

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.BatteryManager
import android.os.PowerManager
import android.provider.Settings
import android.Manifest
import android.content.pm.PackageManager
import android.os.StatFs
import android.os.SystemClock
import android.os.IBinder
import android.app.Activity
import android.net.Uri
import android.net.TrafficStats
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.BinaryMessenger
import android.os.Handler
import android.os.Looper
import android.app.PendingIntent
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ContextMenu
import android.view.MenuItem
import android.view.inputmethod.InputMethodManager
import com.termux.terminal.TerminalSession
import com.termux.terminal.TerminalSessionClient
import com.termux.view.TerminalView
import com.termux.view.TerminalViewClient
import java.io.BufferedInputStream
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.atomic.AtomicLong
import java.net.URL
import java.security.MessageDigest
import java.util.zip.GZIPInputStream
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import java.util.zip.ZipEntry
import org.json.JSONObject

class MainActivity : FlutterActivity() {
    private var pendingResult: MethodChannel.Result? = null
    private var pendingAction: String = ""
    private var pendingArgs: Map<String, Any?> = emptyMap()

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode !in 4101..4104) return
        val result = pendingResult ?: return
        pendingResult = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            runOnUiThread { result.success(null) }; return
        }
        val action = pendingAction; val args = pendingArgs
        Thread {
            try {
                val out: Any? = when (action) {
                    "importFolder" -> data.data?.let { Engine.importTree(this, it, args) }
                    "importZip" -> data.data?.let { Engine.importZip(this, it, args) }
                    "importFiles" -> Engine.importFiles(this, collectUris(data), args)
                    "download" -> data.data?.let { Engine.writeDownload(this, it, args) }
                    else -> null
                }
                runOnUiThread { result.success(out) }
            } catch (e: Exception) {
                runOnUiThread { result.error("import", e.message, null) }
            }
        }.start()
    }

    private fun collectUris(data: Intent): List<Uri> {
        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip -> for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let { uris.add(it) } }
        if (uris.isEmpty()) data.data?.let { uris.add(it) }
        return uris
    }

    fun launchPicker(action: String, args: Map<String, Any?>, result: MethodChannel.Result) {
        if (!Engine.installed(this)) { result.error("import", "Install Ubuntu first, then import your project.", null); return }
        if (pendingResult != null) { result.error("import", "Another picker is already open.", null); return }
        if (action != "download") Engine.importCancelled = false
        pendingResult = result; pendingAction = action; pendingArgs = args
        val intent = when (action) {
            "importFolder" -> Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            "download" -> Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                type = "application/octet-stream"
                putExtra(Intent.EXTRA_TITLE, (args["fileName"] as? String) ?: "download")
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            }
            else -> Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                type = if (action == "importZip") "application/zip" else "*/*"
                if (action == "importFiles") putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }
        val code = when (action) { "importFolder" -> 4101; "importZip" -> 4102; "importFiles" -> 4103; else -> 4104 }
        @Suppress("DEPRECATION") startActivityForResult(intent, code)
    }

    // Termux text-selection "More..." calls view.showContextMenu().
    // Without a registered context menu it silently did nothing, so the
    // item looked unclickable. Registering one routes it to Dart's
    // terminal settings sheet for that session.
    private var contextMenuSessionId: String = ""
    override fun onCreateContextMenu(menu: ContextMenu, v: View,
                                     menuInfo: ContextMenu.ContextMenuInfo?) {
        super.onCreateContextMenu(menu, v, menuInfo)
        contextMenuSessionId = RailHostTerminalFactory.idForView(v) ?: ""
        menu.setHeaderTitle("Terminal")
        menu.add(0, 9101, 0, "More\u2026 terminal settings")
        menu.add(0, 9102, 1, "Paste")
        menu.add(0, 9103, 2, "Clear terminal")
    }
    override fun onContextItemSelected(item: MenuItem): Boolean {
        val id = contextMenuSessionId
        when (item.itemId) {
            9101 -> RailHostTerminalFactory.channel?.invokeMethod(
                "more", mapOf("id" to id))
            9102 -> RailHostTerminalFactory.views[id]?.paste()
            9103 -> RailHostTerminalFactory.sessions[id]?.let {
                val b = "\u000c".toByteArray(); it.write(b, 0, b.size) }
            else -> return super.onContextItemSelected(item)
        }
        return true
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Live terminal: stream stdout/stderr chunk by chunk as the
        // command runs, like Termux, instead of readText() at the end.
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "railhost/terminal", RailHostTerminalFactory(this))
        val pty = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "railhost/pty")
        RailHostTerminalFactory.channel = pty
        pty.setMethodCallHandler { call, result ->
            val id = call.argument<String>("id") ?: ""
            when (call.method) {
                "key" -> {
                    val data = call.argument<String>("data") ?: ""
                    RailHostTerminalFactory.sessions[id]?.write(data.toByteArray(), 0, data.toByteArray().size)
                    result.success(true)
                }
                "modifier" -> { // sticky CTRL/ALT from the shortcut bar
                    RailHostTerminalFactory.ctrl[id] = call.argument<Boolean>("ctrl") ?: false
                    RailHostTerminalFactory.alt[id] = call.argument<Boolean>("alt") ?: false
                    result.success(true)
                }
                "keyboard" -> {
                    RailHostTerminalFactory.views[id]?.toggleKeyboard()
                    result.success(true)
                }
                "close" -> { // end one terminal session, others keep running
                    RailHostTerminalFactory.closeSession(id)
                    result.success(true)
                }
                "paste" -> {
                    RailHostTerminalFactory.views[id]?.paste()
                    result.success(true)
                }
                "getFontSize" -> result.success(
                    getSharedPreferences("railhost", Context.MODE_PRIVATE)
                        .getInt("terminalFontSize", 24))
                "setFontSize" -> {
                    val size = (call.argument<Int>("size") ?: 24).coerceIn(12, 48)
                    getSharedPreferences("railhost", Context.MODE_PRIVATE).edit()
                        .putInt("terminalFontSize", size).apply()
                    RailHostTerminalFactory.applyFontSize(size)
                    result.success(size)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "railhost/terminal")
            .setStreamHandler(object : EventChannel.StreamHandler {
                private var proc: Process? = null
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    val cmd = (arguments as? Map<*, *>)?.get("command") as? String ?: ""
                    Thread {
                        try {
                            val p = Engine.shell(this@MainActivity, cmd,
                                mapOf("PYTHONUNBUFFERED" to "1", "TERM" to "xterm-256color", "COLORTERM" to "truecolor"))
                            proc = p
                            val buf = ByteArray(1024)
                            while (true) {
                                val n = p.inputStream.read(buf)
                                if (n < 0) break
                                if (n > 0) {
                                    val chunk = String(buf, 0, n, Charsets.UTF_8)
                                    runOnUiThread { events.success(chunk) }
                                }
                            }
                            p.waitFor()
                            runOnUiThread { events.endOfStream() }
                        } catch (e: Exception) {
                            runOnUiThread { events.error("terminal", e.message, null) }
                        }
                    }.start()
                }
                override fun onCancel(arguments: Any?) {
                    proc?.destroy(); proc = null
                }
            })
        val importProgress = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "railhost/import_progress")
        Engine.importProgress = { map ->
            runOnUiThread { importProgress.invokeMethod("progress", map) }
        }
        EngineChannel.register(this, flutterEngine.dartExecutor.binaryMessenger, this)
    }
}

// Engine method channel shared by the UI engine and the headless
// background engine in HostService, so auto-restart after boot/kill
// runs the exact same Dart deploy logic. Activity-only actions
// (file pickers, permission prompts) fail honestly in background.
object EngineChannel {
    private val mainHandler = Handler(Looper.getMainLooper())
    fun register(ctx: Context, messenger: BinaryMessenger,
                 activity: MainActivity?) {
        fun ui(block: () -> Unit) { mainHandler.post(block) }
MethodChannel(messenger, "railhost/engine")
    .setMethodCallHandler { call, result ->
        if (call.method in listOf("importFolder", "importZip", "importFiles", "downloadFile")) {
            @Suppress("UNCHECKED_CAST")
            val args = (call.arguments as? Map<String, Any?>) ?: emptyMap()
            val action = if (call.method == "downloadFile") "download" else call.method
            ui { if (activity != null) activity.launchPicker(action, args, result)
                else result.error("picker", "Open RailHost to pick files.", null) }
            return@setMethodCallHandler
        }
        if (call.method == "cancelImport") {
            Engine.importCancelled = true
            ui { result.success(true) }
            return@setMethodCallHandler
        }
        Thread {
            try {
                when (call.method) {
                    "info" -> ui { result.success(mapOf(
                        "installed" to Engine.installed(ctx),
                        "baseReady" to Engine.basePackagesReady(ctx),
                        "proot" to Engine.prootOk(ctx),
                        "lanIp" to Engine.lanIp(),
                        "memTotal" to Engine.memInfo().first,
                        "memAvail" to Engine.memInfo().second,
                        "cpuPercent" to Engine.cpuPercent(),
                        "cpuSource" to Engine.cpuSource,
                        "diskTotal" to Engine.disk(ctx).first,
                        "diskAvail" to Engine.disk(ctx).second,
                        "battery" to Engine.battery(ctx),
                        "batteryExempt" to (ctx.getSystemService(PowerManager::class.java)
                            ?.isIgnoringBatteryOptimizations(ctx.packageName) == true),
                        "net" to Engine.netBytes().let { listOf(it.first, it.second) },
                        "uptime" to SystemClock.elapsedRealtime(),
                        "proxy" to Engine.proxyInfo()
                    )) }
                    "install" -> {
                        val r = Engine.installUbuntu(ctx) { }
                        if (r.isSuccess) ui { result.success("Ubuntu installed") }
                        else ui { result.error("install", r.exceptionOrNull()?.message, null) }
                    }
                    "installBase" -> {
                        val ok = Engine.ensureBasePackages(ctx, "base-packages")
                        if (ok) ui { result.success("Base packages installed") }
                        else ui { result.error("installBase",
                            "Base packages failed to install. Check the " +
                            "connection and tap Install base packages again.", null) }
                    }
                    "exec" -> {
                        val cmd = call.argument<String>("command") ?: ""
                        val p = Engine.shell(ctx, cmd)
                        val out = p.inputStream.bufferedReader().readText(); p.waitFor()
                        ui { result.success(out) }
                    }
                    "start" -> {
                        val id = call.argument<String>("id") ?: ""
                        val cmd = call.argument<String>("command") ?: ""
                        @Suppress("UNCHECKED_CAST")
                        val env = (call.argument<Map<String, Any>>("env") ?: emptyMap())
                            .mapValues { it.value.toString() }
                        val name = call.argument<String>("name") ?: ""
                        val port = call.argument<Int>("port") ?: 0
                        val proxyPort = call.argument<Int>("proxyPort") ?: 0
                        val ok = Engine.startGeneric(ctx, id, name, port, cmd, env, proxyPort)
                        ui { result.success(ok) }
                    }
                    "ensureRuntime" -> {
                        val id = call.argument<String>("id") ?: ""
                        val binary = call.argument<String>("binary") ?: ""
                        val packages = call.argument<String>("packages") ?: ""
                        val ok = Engine.ensureRuntime(ctx, id, binary, packages)
                        ui { result.success(ok) }
                    }
                    "prepareProject" -> {
                        val id = call.argument<String>("id") ?: ""
                        val name = call.argument<String>("name") ?: ""
                        val kind = call.argument<String>("kind") ?: ""
                        @Suppress("UNCHECKED_CAST")
                        val env = (call.argument<Map<String, Any>>("env") ?: emptyMap())
                            .mapValues { it.value.toString() }
                        val ok = Engine.prepareProject(ctx, id, name, kind, env)
                        ui { result.success(ok) }
                    }
                    "probe" -> {
                        val port = call.argument<Int>("port") ?: 0
                        val path = call.argument<String>("path") ?: "/"
                        val tcpOnly = call.argument<Boolean>("tcpOnly") ?: false
                        val strict = call.argument<Boolean>("strict") ?: false
                        val ok = Engine.probe(port, path, tcpOnly, strict)
                        ui { result.success(ok) }
                    }
                    "serviceMemory" -> {
                        val mb = Engine.serviceMemoryMb(ctx,
                            call.argument<String>("id") ?: "",
                            call.argument<String>("name") ?: "")
                        ui { result.success(mb) }
                    }
                    "exitCode" -> {
                        val code = Engine.exitCodes[call.argument<String>("id") ?: ""]
                        ui { result.success(code) }
                    }
                    "claimDeploy" -> ui { result.success(
                        Engine.claimDeploy(call.argument<String>("id") ?: "")) }
                    "releaseDeploy" -> {
                        Engine.releaseDeploy(call.argument<String>("id") ?: "")
                        ui { result.success(true) } }
                    "claimSupervise" -> ui { result.success(
                        Engine.claimSupervise(call.argument<String>("id") ?: "")) }
                    "releaseSupervise" -> {
                        Engine.releaseSupervise(call.argument<String>("id") ?: "")
                        ui { result.success(true) } }
                    "deployCancelled" -> ui { result.success(
                        Engine.isDeployCancelled(call.argument<String>("id") ?: "")) }
                    "stop" -> {
                        if (call.argument<Boolean>("cancelDeploy") == true) Engine.markDeployCancelled(call.argument<String>("id") ?: "")
                        Engine.stopService(ctx, call.argument<String>("id") ?: "",
                        call.argument<String>("name") ?: "", call.argument<Int>("port") ?: 0)
                        ui { result.success(true) } }
                    "renameService" -> { val r = Engine.renameServiceFully(ctx,
                        call.argument<String>("id") ?: "",
                        call.argument<String>("oldName") ?: "",
                        call.argument<String>("newName") ?: "",
                        call.argument<Int>("port") ?: 0)
                        ui { result.success(r) } }
                    "deleteService" -> { val r = Engine.deleteServiceFully(ctx,
                        call.argument<String>("id") ?: "",
                        call.argument<String>("name") ?: "",
                        call.argument<Int>("port") ?: 0)
                        ui { result.success(r) } }
                    "orphanScan" -> { val known = (call.argument<List<*>>("known") ?: emptyList<Any>())
                            .map { it.toString() }.toSet()
                        val r = Engine.orphanScan(ctx, known)
                        ui { result.success(r) } }
                    "cleanupOrphans" -> { val known = (call.argument<List<*>>("known") ?: emptyList<Any>())
                            .map { it.toString() }.toSet()
                        val only = (call.argument<List<*>>("only") ?: emptyList<Any>())
                            .map { it.toString() }.toSet()
                        val r = Engine.cleanupOrphans(ctx, known, only)
                        ui { result.success(r) } }
                    "running" -> { val r = Engine.isRunning(ctx, call.argument<String>("id") ?: "",
                        call.argument<String>("name") ?: "", call.argument<Int>("port") ?: 0)
                        ui { result.success(r) } }
                    "ensureProxy" -> {
                        val id = call.argument<String>("id") ?: ""
                        val port = call.argument<Int>("port") ?: 0
                        val proxyPort = call.argument<Int>("proxyPort") ?: 0
                        val r = Engine.ensureProxy(id, port, proxyPort)
                        ui { result.success(r) }
                    }
                    "logs" -> ui { result.success(Engine.logs[call.argument<String>("id")]?.toList() ?: emptyList<String>()) }
                    "clearLogs" -> {
                        // New deployment, new log: the previous
                        // deployment's lines were already
                        // snapshotted into its own saved log.
                        Engine.logs.remove(call.argument<String>("id"))
                        ui { result.success(true) }
                    }
                    "volumeInfo" -> {
                        val names = (call.argument<List<*>>("names") ?: emptyList<Any>())
                            .map { it.toString() }
                        val r = Engine.volumeInfo(ctx, names)
                        ui { result.success(r) }
                    }
                    "clearVolume" -> {
                        val r = Engine.clearVolume(ctx,
                            call.argument<String>("name") ?: "")
                        ui { result.success(r) }
                    }
                    "portFree" -> {
                        val port = call.argument<Int>("port") ?: 0
                        ui { result.success(Engine.isPortFree(port)) }
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        ui {
                            try {
                                val uri = Uri.parse(url)
                                check(uri.scheme == "http" || uri.scheme == "https")
                                ctx.startActivity(Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("openUrl", e.message, null)
                            }
                        }
                    }
                    "shareText" -> {
                        val title = call.argument<String>("title") ?: "RailHost logs"
                        val text = call.argument<String>("text") ?: ""
                        ui {
                            val send = Intent(Intent.ACTION_SEND).apply {
                                type = "text/plain"
                                putExtra(Intent.EXTRA_SUBJECT, title)
                                putExtra(Intent.EXTRA_TEXT, text)
                            }
                            ctx.startActivity(Intent.createChooser(send, title).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            result.success(true)
                        }
                    }
                    "requestPermissions" -> {
                        // First open: notification permission, battery
                        // optimization exemption, background service.
                        // Background engine never prompts.
                        if (activity != null && Build.VERSION.SDK_INT >= 33 &&
                            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 41)
                        }
                        val pm = ctx.getSystemService(PowerManager::class.java)
                        if (activity != null && pm != null &&
                            !pm.isIgnoringBatteryOptimizations(ctx.packageName)) {
                            runCatching { activity.startActivity(Intent(
                                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                Uri.parse("package:${ctx.packageName}"))) }
                        }
                        HostService.start(ctx)
                        ui { result.success(true) }
                    }
                    "batteryStatus" -> {
                        val pm = ctx.getSystemService(PowerManager::class.java)
                        ui { result.success(mapOf(
                            "exempt" to (pm?.isIgnoringBatteryOptimizations(ctx.packageName) == true),
                            "manufacturer" to Build.MANUFACTURER,
                            "model" to Build.MODEL)) }
                    }
                    "requestBatteryExemption" -> {
                        if (activity == null) {
                            ui { result.error("battery", "Open RailHost first.", null) }
                        } else {
                            val pm = ctx.getSystemService(PowerManager::class.java)
                            if (pm?.isIgnoringBatteryOptimizations(ctx.packageName) == true) {
                                ui { result.success(true) }
                            } else {
                                runCatching { activity.startActivity(Intent(
                                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                    Uri.parse("package:${ctx.packageName}"))) }
                                ui { result.success(false) }
                            }
                        }
                    }
                    "foreground" -> {
                        val on = call.argument<Boolean>("on") ?: true
                        if (on) HostService.start(ctx)
                        else ctx.stopService(Intent(ctx, HostService::class.java))
                        ui { result.success(true) }
                    }
                    "packageStatus" -> {
                        val binary = call.argument<String>("binary") ?: ""
                        val versionCmd = call.argument<String>("versionCmd") ?: "$binary --version"
                        val r = Engine.packageStatus(ctx, binary, versionCmd)
                        ui { result.success(r) }
                    }
                    "installScript" -> {
                        val id = call.argument<String>("id") ?: "packages"
                        val script = call.argument<String>("script") ?: ""
                        val ok = Engine.installScript(ctx, id, script)
                        ui { result.success(ok) }
                    }
                    "installPackage" -> {
                        val binary = call.argument<String>("binary") ?: ""
                        val packages = call.argument<String>("packages") ?: ""
                        val ok = Engine.ensureRuntime(ctx, "packages", binary, packages)
                        ui { result.success(ok) }
                    }
                    "readFile" -> { val r = Engine.readFile(ctx,
                        call.argument<String>("service") ?: "", call.argument<String>("path") ?: "")
                        ui { result.success(r) } }
                    "writeFile" -> { val r = Engine.writeFile(ctx,
                        call.argument<String>("service") ?: "", call.argument<String>("path") ?: "",
                        call.argument<String>("content") ?: "")
                        ui { result.success(r) } }
                    "listFiles" -> { val r = Engine.listFiles(ctx,
                        call.argument<String>("service") ?: "", call.argument<String>("path") ?: "")
                        ui { result.success(r) } }
                    "deleteFile" -> { val r = Engine.deleteFile(ctx,
                        call.argument<String>("service") ?: "", call.argument<String>("path") ?: "")
                        ui { result.success(r) } }
                    "dbQuery" -> {
                        val r = Engine.dbQuery(ctx,
                            call.argument<String>("engine") ?: "",
                            call.argument<String>("name") ?: "",
                            call.argument<Int>("port") ?: 0,
                            call.argument<String>("dbName") ?: "",
                            call.argument<String>("user") ?: "",
                            call.argument<String>("password") ?: "",
                            call.argument<String>("sql") ?: "",
                            call.argument<Boolean>("header") ?: true)
                        ui { result.success(r) }
                    }
                    "hideEnv" -> { val r = Engine.hideEnvFiles(ctx,
                        call.argument<String>("service") ?: "")
                        ui { result.success(r) } }
                    "makeDir" -> { val r = Engine.makeDir(ctx,
                        call.argument<String>("service") ?: "", call.argument<String>("path") ?: "")
                        ui { result.success(r) } }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                ui { result.error("engine", e.message, null) }
            }
        }.start()
    }
    }
}

object Engine {
    const val UBUNTU_URL = "https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.5-base-arm64.tar.gz"
    const val UBUNTU_SHA = "a91d5a93010193712d346d761372b7c9db6dfcf093893161c64ca107f05914f2"
    val processes = mutableMapOf<String, Process>()
    val logs = mutableMapOf<String, MutableList<String>>()
    val startedAt = mutableMapOf<String, Long>()
    // Last exit code per tracked process, for the restart policy:
    // "On failure" must not restart a clean exit 0, "Always" must.
    val exitCodes = mutableMapOf<String, Int>()
    // Cross-engine claims: UI and background Flutter engines share
    // this process and this object, but not their Dart Stores.
    // Without these, both could deploy/supervise one service at
    // once, each killing the other's process in a loop.
    private val deployClaims = mutableSetOf<String>()
    private val superviseClaims = mutableSetOf<String>()
    private val cancelledDeploys = mutableSetOf<String>()
    @Synchronized fun claimDeploy(id: String): Int {
        if (!deployClaims.add(id)) return 0
        cancelledDeploys.remove(id)
        return 1
    }
    @Synchronized fun releaseDeploy(id: String) { deployClaims.remove(id) }
    @Synchronized fun claimSupervise(id: String): Int =
        if (superviseClaims.add(id)) 1 else 0
    @Synchronized fun releaseSupervise(id: String) { superviseClaims.remove(id) }
    @Synchronized fun markDeployCancelled(id: String) { cancelledDeploys.add(id) }
    @Synchronized fun isDeployCancelled(id: String): Int =
        if (cancelledDeploys.contains(id)) 1 else 0
    // Per-service network measurement: PRoot shares the Android network
    // namespace, so /proc/net and process io cannot separate services.
    // A local TCP reverse proxy in front of each service counts the bytes
    // that pass through it. Traffic that bypasses the proxy port and hits
    // the service port directly is not counted; the UI labels it as such.
    val proxyServers = mutableMapOf<String, ServerSocket>()
    val proxyPorts = mutableMapOf<String, Int>()
    val proxyTargets = mutableMapOf<String, Int>()
    val proxyIn = mutableMapOf<String, AtomicLong>()
    val proxyOut = mutableMapOf<String, AtomicLong>()
    fun proxyInfo(): Map<String, List<Long>> = proxyPorts.mapValues { (id, port) ->
        listOf(port.toLong(), proxyIn[id]?.get() ?: 0L, proxyOut[id]?.get() ?: 0L)
    }
    // The proxy port is the service's public LAN address. Dart owns it:
    // allocated once, persisted, and passed in here, so restart/redeploy
    // bind the SAME port and the URL never moves on its own. Only an
    // explicit Random port/Save in Networking changes it. Port 0
    // (ephemeral) is only a fallback for callers that pass none.
    @Synchronized fun ensureProxy(id: String, targetPort: Int, wantedProxyPort: Int = 0): Int {
        if (targetPort <= 0) return 0
        // The process port can move (Random port/Save, PORT variable)
        // while the proxy port stays: update the forwarding target in
        // place instead of keeping the stale closure target, which
        // made the LAN/tunnel address connect to a dead port.
        proxyTargets[id] = targetPort
        proxyServers[id]?.let {
            if (!it.isClosed && (wantedProxyPort <= 0 || proxyPorts[id] == wantedProxyPort)) {
                return proxyPorts[id] ?: 0
            }
            stopProxy(id) // explicit port change: rebind on the new port
            proxyTargets[id] = targetPort
        }
        return runCatching {
            var bound: ServerSocket? = null
            var lastError: Exception? = null
            // Retry the same wanted port briefly: on restart the old
            // socket may still be closing. Never silently pick another.
            for (attempt in 0 until 20) {
                try {
                    bound = ServerSocket().apply {
                        reuseAddress = true
                        bind(java.net.InetSocketAddress("0.0.0.0", wantedProxyPort), 50)
                    }
                    break
                } catch (e: Exception) {
                    lastError = e
                    if (wantedProxyPort <= 0) break
                    Thread.sleep(150)
                }
            }
            val server = bound ?: throw (lastError ?: Exception("proxy bind failed"))
            proxyServers[id] = server; proxyPorts[id] = server.localPort
            proxyIn.getOrPut(id) { AtomicLong(0) }; proxyOut.getOrPut(id) { AtomicLong(0) }
            Thread {
                while (!server.isClosed) {
                    val client = runCatching { server.accept() }.getOrNull() ?: break
                    Thread {
                        runCatching {
                            Socket("127.0.0.1", proxyTargets[id] ?: targetPort).use { upstream ->
                                val up = Thread { pump(client, upstream, proxyIn[id]!!) }
                                up.start(); pump(upstream, client, proxyOut[id]!!); up.join(2000)
                            }
                        }; runCatching { client.close() }
                    }.start()
                }
            }.start()
            server.localPort
        }.getOrDefault(0)
    }
    fun pump(from: Socket, to: Socket, counter: AtomicLong) {
        runCatching {
            val buf = ByteArray(16384); val input = from.getInputStream()
            val output = to.getOutputStream()
            while (true) {
                val n = input.read(buf); if (n < 0) break
                counter.addAndGet(n.toLong()); output.write(buf, 0, n); output.flush()
            }
        }; runCatching { to.shutdownOutput() }
    }
    fun stopProxy(id: String) {
        runCatching { proxyServers.remove(id)?.close() }; proxyPorts.remove(id); proxyTargets.remove(id)
    }
    fun rootfs(c: Context) = File(c.filesDir, "ubuntu")
    fun installed(c: Context) = File(rootfs(c), "etc/os-release").exists()
    fun nativeDir(c: Context) = c.applicationInfo.nativeLibraryDir
    // PRoot itself (host side) needs a writable temp dir before the guest
    // starts. Android's default TMPDIR may not exist for this process, which
    // produced "can't create temporary file" during apt installs. Always
    // point PROOT_TMP_DIR at the app cache and create it first.
    fun prootTmpDir(c: Context): File = File(c.cacheDir, "proot-tmp").apply { mkdirs() }
    fun prootOk(c: Context): String = runCatching {
        val pb = ProcessBuilder(File(nativeDir(c), "libproot.so").absolutePath, "--version")
        pb.environment()["PROOT_LOADER"] = File(nativeDir(c), "libproot-loader.so").absolutePath
        pb.environment()["PROOT_TMP_DIR"] = prootTmpDir(c).absolutePath
        pb.redirectErrorStream(true)
        val p = pb.start(); val out = p.inputStream.bufferedReader().readText(); p.waitFor()
        out.lineSequence().firstOrNull() ?: "PRoot runs"
    }.getOrElse { "PRoot not available: ${it.message}" }

    fun installUbuntu(c: Context, onProgress: (String) -> Unit): Result<Unit> = runCatching {
        val archive = File(c.cacheDir, "ubuntu-base.tar.gz")
        onProgress("Downloading Ubuntu 24.04 ARM64 (about 30 MB)…")
        val conn = URL(UBUNTU_URL).openConnection() as HttpURLConnection
        conn.connectTimeout = 30000; conn.readTimeout = 60000
        conn.inputStream.use { input -> FileOutputStream(archive).use { input.copyTo(it) } }
        onProgress("Verifying SHA-256…")
        val digest = MessageDigest.getInstance("SHA-256")
        archive.inputStream().use { val buf = ByteArray(65536); while (true) { val n = it.read(buf); if (n < 0) break; digest.update(buf, 0, n) } }
        val sha = digest.digest().joinToString("") { "%02x".format(it) }
        check(sha == UBUNTU_SHA) { "Checksum mismatch, download discarded" }
        onProgress("Extracting…")
        val staging = File(c.filesDir, "ubuntu.staging"); staging.deleteRecursively(); staging.mkdirs()
        extractTarGz(archive, staging)
        rootfs(c).deleteRecursively()
        check(staging.renameTo(rootfs(c))) { "Could not move Ubuntu into place" }
        File(c.filesDir, "rootfs-repair-v2").delete()
        prepareRootfs(c)
        archive.delete()
        onProgress("Installing base packages (fish, curl, nano, git…)…")
        check(ensureBasePackages(c, "base-packages")) {
            "Ubuntu downloaded, but base packages (fish, curl, nano, " +
            "git) failed to install. Check the connection and tap " +
            "Install base packages to retry; Ubuntu is not re-downloaded."
        }
        onProgress("Ubuntu installed")
    }

    // Base tools every RailHost Ubuntu must have from the first
    // install: fish (default shell), curl/wget, nano, git, archives,
    // procps/iproute2, gnupg. build-essential is deliberately left
    // out (size/time on a phone); project preparation installs it
    // only when a native build actually needs it.
    val BASE_PACKAGES = "fish nano curl wget ca-certificates git unzip zip procps iproute2 gnupg"
    fun basePackagesReady(c: Context): Boolean {
        if (!installed(c)) return false
        val root = rootfs(c)
        return listOf("usr/bin/fish", "usr/bin/curl", "usr/bin/nano",
            "usr/bin/git", "usr/bin/wget", "usr/bin/unzip",
            "usr/bin/zip", "usr/bin/ps", "usr/sbin/ip",
            "usr/bin/gpg")
            .all { File(root, it).exists() }
    }
    fun ensureBasePackages(c: Context, id: String): Boolean {
        if (basePackagesReady(c)) return true
        appendLog(id, "Installing base packages: $BASE_PACKAGES…")
        val ok = aptInstall(c, id, BASE_PACKAGES)
        if (ok) prepareRootfs(c)
        appendLog(id, if (ok) "Base packages installed."
            else "Base packages failed to install.")
        return ok && basePackagesReady(c)
    }

    private fun extractTarGz(archive: File, dest: File) {
        GZIPInputStream(BufferedInputStream(archive.inputStream())).use { gz ->
            val header = ByteArray(512)
            while (true) {
                var read = 0
                while (read < 512) { val n = gz.read(header, read, 512 - read); if (n < 0) break; read += n }
                if (read < 512) break
                if (header.all { it == 0.toByte() }) break
                fun str(off: Int, len: Int) = String(header, off, len).trim('\u0000', ' ')
                var name = str(0, 100)
                val prefix = str(345, 155); if (prefix.isNotEmpty()) name = "$prefix/$name"
                val size = str(124, 12).toLongOrNull(8) ?: 0L
                val type = header[156].toInt().toChar()
                val outFile = File(dest, name)
                check(outFile.canonicalPath.startsWith(dest.canonicalPath)) { "Unsafe path in archive" }
                when (type) {
                    '5' -> { outFile.mkdirs(); outFile.setReadable(true, false); outFile.setWritable(true, false); outFile.setExecutable(true, false) }
                    '0', '\u0000' -> {
                        outFile.parentFile?.mkdirs()
                        FileOutputStream(outFile).use { out ->
                            var remaining = size; val buf = ByteArray(65536)
                            while (remaining > 0) { val n = gz.read(buf, 0, minOf(buf.size.toLong(), remaining).toInt()); if (n < 0) break; out.write(buf, 0, n); remaining -= n }
                        }
                        val mode = str(100, 8).toIntOrNull(8) ?: 420
                        outFile.setExecutable(mode and 73 != 0, false); outFile.setReadable(true, false); outFile.setWritable(true, false)
                    }
                    '2' -> { outFile.parentFile?.mkdirs(); runCatching { java.nio.file.Files.createSymbolicLink(outFile.toPath(), java.nio.file.Paths.get(str(157, 100))) } }
                    else -> { var remaining = size; val buf = ByteArray(65536); while (remaining > 0) { val n = gz.read(buf, 0, minOf(buf.size.toLong(), remaining).toInt()); if (n < 0) break; remaining -= n } }
                }
                if (type == '0' || type == '\u0000') { /* data consumed above */ }
                val pad = (512 - (size % 512)) % 512
                var skipped = 0L; while (skipped < pad) { val n = gz.skip(pad - skipped); if (n <= 0) break; skipped += n }
            }
        }
    }

    fun prepareRootfs(c: Context) {
        val root = rootfs(c)
        // PRoot bind-mounts host tmp over guest /tmp; the guest mount point must
        // exist or PRoot warns it cannot canonicalize /tmp and cannot create
        // its f2fs probe temp directory.
        listOf("tmp", "var/tmp", "root", "etc", "root/apps", "root/data",
            "var/lib/dpkg", "var/lib/dpkg/updates", "var/lib/dpkg/info",
            "var/lib/dpkg/triggers", "var/lib/apt/lists/partial",
            "var/cache/apt/archives/partial", "var/log/apt",
            "etc/apt/apt.conf.d", "etc/dpkg/dpkg.cfg.d", "usr/local").forEach {
            val d = File(root, it); d.mkdirs()
            // Rootfs was extracted without real root ownership; the app uid
            // owns everything and proot -0 fakes root. Owner-writable dirs
            // are what dpkg/apt actually need (status-old backup, lists).
            d.setReadable(true, false); d.setWritable(true, false); d.setExecutable(true, false)
        }
        File(c.filesDir, "tmp").mkdirs()
        prootTmpDir(c)
        File(root, "root/.npm").mkdirs()
        // dpkg status files must be writable; drop a broken status-old
        // symlink left by an interrupted install.
        listOf("var/lib/dpkg/status", "var/lib/dpkg/status-old").forEach { rel ->
            val f = File(root, rel)
            if (java.nio.file.Files.isSymbolicLink(f.toPath()) && !f.exists()) f.delete()
            if (f.exists()) { f.setReadable(true, false); f.setWritable(true, false) }
        }
        // apt normally drops privileges to the _apt sandbox user, which
        // cannot write the app-owned rootfs under proot fake-root. Keep apt
        // as (fake) root, and let dpkg skip fsync (unsafe-io) on phone flash.
        runCatching {
            File(root, "etc/apt/apt.conf.d/99railhost").writeText(
                "APT::Sandbox::User \"root\";\nAcquire::Languages \"none\";\n")
            File(root, "etc/dpkg/dpkg.cfg.d/99railhost").writeText("force-unsafe-io\n")
        }
        val resolv = File(root, "etc/resolv.conf")
        if (!resolv.exists() || resolv.readText().isBlank()) {
            runCatching { resolv.writeText("nameserver 1.1.1.1\nnameserver 8.8.8.8\n") }
        }
        // Ubuntu Base in app storage has no usable hostname/hosts entry.
        // MariaDB's installer calls resolveip on localhost and aborts
        // before creating privilege tables when this is missing, leaving
        // a half-initialized datadir. Repair on every prepare so existing
        // installs heal on update without re-downloading Ubuntu.
        runCatching {
            val hosts = File(root, "etc/hosts")
            var text = if (hosts.exists()) hosts.readText() else ""
            if (!Regex("(?m)^127\\.0\\.0\\.1\\s+.*\\blocalhost\\b").containsMatchIn(text)) {
                if (text.isNotEmpty() && !text.endsWith("\n")) text += "\n"
                text += "127.0.0.1 localhost railhost\n"
            }
            if (!Regex("(?m)^::1\\s+.*\\blocalhost\\b").containsMatchIn(text)) {
                text += "::1 localhost ip6-localhost ip6-loopback\n"
            }
            hosts.writeText(text)
            hosts.setReadable(true, false); hosts.setWritable(true, false)
            File(root, "etc/hostname").writeText("railhost\n")
            val nsswitch = File(root, "etc/nsswitch.conf")
            if (nsswitch.exists()) {
                val lines = nsswitch.readLines().toMutableList()
                val idx = lines.indexOfFirst { it.trimStart().startsWith("hosts:") }
                if (idx >= 0) lines[idx] = "hosts: files dns" else lines += "hosts: files dns"
                nsswitch.writeText(lines.joinToString("\n") + "\n")
            }
        }
        // Android supplementary groups are inherited by the PRoot child
        // even though -0 fakes uid/gid 0. Ubuntu has no names for those
        // Android GIDs (for example 3003 inet and the per-app groups), so
        // login shell startup printed "groups: cannot find name for
        // group ID ..." before the prompt. Give every inherited GID a
        // harmless /etc/group entry. This runs on every prepare, so an
        // existing Ubuntu heals on update without being re-downloaded.
        runCatching {
            synchronized(this) {
                val inherited = linkedSetOf<Int>()
                File("/proc/self/status").readLines()
                    .filter { it.startsWith("Gid:") || it.startsWith("Groups:") }
                    .forEach { line ->
                        line.substringAfter(':').trim().split(Regex("\\s+"))
                            .mapNotNull { it.toIntOrNull() }
                            .let { inherited.addAll(it) }
                    }
                val groupFile = File(root, "etc/group")
                val existing = if (groupFile.exists()) groupFile.readText() else ""
                val knownGids = mutableSetOf<Int>()
                val knownNames = mutableSetOf<String>()
                existing.lineSequence().forEach { line ->
                    val parts = line.split(':')
                    if (parts.size >= 3) {
                        knownNames += parts[0]
                        parts[2].toIntOrNull()?.let { knownGids += it }
                    }
                }
                val additions = inherited.filter { it > 0 && it !in knownGids }
                    .map { gid ->
                        var name = when (gid) {
                            3003 -> "inet"
                            9997 -> "everybody"
                            else -> "android_gid_$gid"
                        }
                        if (name in knownNames) name = "android_gid_$gid"
                        knownNames += name
                        "$name:x:$gid:"
                    }
                if (additions.isNotEmpty()) {
                    val prefix = if (existing.isEmpty() || existing.endsWith("\n")) existing else "$existing\n"
                    groupFile.writeText(prefix + additions.joinToString("\n") + "\n")
                    groupFile.setReadable(true, false); groupFile.setWritable(true, false)
                }
            }
        }
        // Terminal identity: colored prompt and colored ls/grep, like a
        // normal Ubuntu login. Managed block in /root/.bashrc so user
        // edits outside the markers survive; rewritten on every prepare
        // so existing installs heal on update. The old shell was dash
        // (/bin/sh -l), which has no \w prompt escape and no color
        // aliases, so the prompt and ls came out plain.
        runCatching {
            val bashrc = File(root, "root/.bashrc")
            val managed = """
                # >>> RailHost terminal >>>
                export TERM=xterm-256color
                export COLORTERM=truecolor
                export PS1='\[\e[1;32m\]root@railhost\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\]# '
                if command -v dircolors >/dev/null 2>&1; then
                    eval "$(dircolors -b)"
                fi
                alias ls='ls --color=auto'
                alias ll='ls -alF --color=auto'
                alias la='ls -A --color=auto'
                alias l='ls -CF --color=auto'
                alias grep='grep --color=auto'
                alias fgrep='fgrep --color=auto'
                alias egrep='egrep --color=auto'
                alias diff='diff --color=auto'
                alias ip='ip --color=auto'
                export HISTCONTROL=ignoredups:erasedups
                shopt -s histappend checkwinsize 2>/dev/null
                # <<< RailHost terminal <<<
            """.trimIndent() + "\n"
            val existing = if (bashrc.exists()) bashrc.readText() else ""
            val cleaned = existing.replace(
                Regex("(?s)# >>> RailHost terminal >>>.*?# <<< RailHost terminal <<<\n?"), "")
            bashrc.writeText(cleaned.trimEnd() + if (cleaned.isBlank()) managed else "\n\n" + managed)
            bashrc.setReadable(true, false); bashrc.setWritable(true, false)
            // Login bash reads .bash_profile/.profile, not .bashrc. Make
            // sure the profile chain reaches .bashrc.
            val profile = File(root, "root/.bash_profile")
            val profileText = if (profile.exists()) profile.readText() else ""
            if (!profileText.contains(".bashrc")) {
                profile.writeText(profileText.trimEnd() +
                    if (profileText.isBlank()) "[ -f ~/.bashrc ] && . ~/.bashrc\n"
                    else "\n[ -f ~/.bashrc ] && . ~/.bashrc\n")
                profile.setReadable(true, false); profile.setWritable(true, false)
            }
        }
        // Fish is the default Terminal/Console shell. Its prompt
        // always shows the full path, including / at the root, with
        // a consistent root@railhost identity. Managed file, so
        // existing installs heal on update without re-download.
        runCatching {
            File(root, "etc/hostname").writeText("railhost\n")
            val fishDir = File(root, "root/.config/fish")
            fishDir.mkdirs()
            File(fishDir, "config.fish").writeText("""
                # Managed by RailHost. User additions belong in
                # ~/.config/fish/conf.d/ so updates keep them.
                set -g fish_greeting
                set -gx TERM xterm-256color
                set -gx COLORTERM truecolor
                function fish_prompt
                    set_color --bold green
                    printf 'root@railhost'
                    set_color normal
                    printf ':'
                    set_color --bold blue
                    printf '%s' (pwd)
                    set_color normal
                    printf '# '
                end
                alias ll='ls -alF --color=auto'
                alias la='ls -A --color=auto'
                alias l='ls -CF --color=auto'
            """.trimIndent() + "\n")
        }
        repairExistingRootfs(c, root)
    }

    // One-time repair for installs extracted by older RailHost versions
    // (tar dir/file modes preserved read-only, so dpkg could not create
    // /var/lib/dpkg/status-old). Runs on upgrade in place; Ubuntu is not
    // re-downloaded. Marker lives outside the rootfs.
    private fun repairExistingRootfs(c: Context, root: File) {
        val marker = File(c.filesDir, "rootfs-repair-v2")
        if (marker.exists() || !File(root, "etc/os-release").exists()) return
        runCatching {
            root.walkTopDown().forEach { f ->
                if (f.isDirectory && !java.nio.file.Files.isSymbolicLink(f.toPath())) {
                    f.setReadable(true, false); f.setWritable(true, false); f.setExecutable(true, false)
                }
            }
            listOf("var/lib/dpkg", "var/lib/apt", "var/cache/apt", "var/log").forEach { rel ->
                File(root, rel).walkTopDown().forEach { f ->
                    if (f.isFile && !java.nio.file.Files.isSymbolicLink(f.toPath())) { f.setReadable(true, false); f.setWritable(true, false) }
                }
            }
            marker.writeText("2")
        }
    }

    private val ansiRegex = Regex("\u001B\\[[0-9;?]*[ -/]*[@-~]|\u001B\\][^\u0007]*\u0007|\u001B[@-Z\\-_]")

    fun appendLog(id: String, line: String) {
        val clean = ansiRegex.replace(line, "").trimEnd()
        val list = logs.getOrPut(id) { mutableListOf() }
        synchronized(list) {
            if (list.lastOrNull() == clean && clean.isNotEmpty()) return
            list += clean; while (list.size > 5000) list.removeAt(0)
        }
    }

    // Stream process output into the log as it arrives, terminal-style.
    // bufferedReader().forEachLine() hid everything until a newline, so
    // apt/npm progress (carriage returns, no newline) and pipe-buffered
    // output appeared only at the end — a failed Node.js deploy copied
    // as just two lines. Read raw chunks, split on CR and LF, and let a
    // CR-terminated progress line replace itself instead of flooding.
    fun streamLogs(id: String, input: java.io.InputStream) {
        val reader = input.bufferedReader(Charsets.UTF_8)
        val buf = CharArray(4096)
        val cur = StringBuilder()
        var lastWasProgress = false
        fun emit(progress: Boolean) {
            val line = ansiRegex.replace(cur.toString(), "").trimEnd()
            cur.clear()
            if (line.isEmpty()) { lastWasProgress = progress; return }
            val list = logs.getOrPut(id) { mutableListOf() }
            synchronized(list) {
                if (lastWasProgress && list.isNotEmpty()) list[list.size - 1] = line
                else if (list.lastOrNull() != line) list += line
                while (list.size > 5000) list.removeAt(0)
            }
            lastWasProgress = progress
        }
        while (true) {
            val n = reader.read(buf)
            if (n < 0) break
            var i = 0
            while (i < n) {
                val ch = buf[i]
                when (ch) {
                    '\n' -> emit(false)
                    '\r' -> if (i + 1 < n && buf[i + 1] == '\n') { i++; emit(false) } else emit(true)
                    else -> cur.append(ch)
                }
                i++
            }
            // A chunk ending mid-line with no delimiter is progress or a
            // prompt: show it now (replaced when the line completes).
            if (cur.isNotEmpty()) {
                val partial = cur.toString()
                emit(true)
                cur.append(partial)
                // emit() consumed cur; keep partial so completion merges.
                // Mark progress so the completed line replaces this one.
                lastWasProgress = true
            }
        }
        if (cur.isNotEmpty()) emit(false)
    }

    private fun runLogged(c: Context, id: String, cmd: String, env: Map<String, String> = emptyMap()): Boolean {
        // Run under a PTY (util-linux `script`) like a real terminal, so
        // apt/npm/composer/pip emit their full live output instead of
        // pipe-buffered summaries. The command travels in an env var to
        // avoid quoting; fall back to plain sh when script is absent.
        val wrapped = "if command -v script >/dev/null 2>&1; then " +
            "exec script -qec \"\$RAILHOST_CMD\" /dev/null; " +
            "else exec /bin/sh -lc \"\$RAILHOST_CMD\"; fi"
        val p = shell(c, wrapped, env + mapOf(
            "RAILHOST_CMD" to cmd,
            "TERM" to "xterm-256color", "COLORTERM" to "truecolor",
            "PYTHONUNBUFFERED" to "1",
            "npm_config_progress" to "true",
            "DEBIAN_FRONTEND" to "noninteractive"))
        streamLogs(id, p.inputStream)
        val code = p.waitFor()
        if (code != 0) appendLog(id, "Command exited with code $code.")
        return code == 0
    }

    // Repair a half-finished apt/dpkg state (e.g. an install interrupted by
    // the PROOT_TMP_DIR failure) before retrying, then install with one
    // full retry. Safe to run repeatedly.
    private fun aptInstall(c: Context, id: String, packages: String): Boolean {
        val repair = "export DEBIAN_FRONTEND=noninteractive; " +
            "mkdir -p /tmp /var/tmp /var/lib/dpkg/updates /var/lib/apt/lists/partial /var/cache/apt/archives/partial; " +
            "chmod 755 /var/lib/dpkg /var/lib/apt /var/cache/apt 2>/dev/null || true; " +
            "chmod -R u+w /var/lib/dpkg /var/lib/apt /var/cache/apt 2>/dev/null || true; " +
            "chown -R root:root /var/lib/dpkg /var/lib/apt /var/cache/apt 2>/dev/null || true; " +
            "[ -L /var/lib/dpkg/status-old ] && [ ! -e /var/lib/dpkg/status-old ] && rm -f /var/lib/dpkg/status-old; " +
            "dpkg --configure -a || true; apt-get -o APT::Sandbox::User=root -f install -y --no-install-recommends || true"
        runLogged(c, id, repair)
        val install = "export DEBIAN_FRONTEND=noninteractive; " +
            "apt-get -o APT::Sandbox::User=root update && apt-get -o APT::Sandbox::User=root install -y --no-install-recommends $packages"
        if (runLogged(c, id, install)) return true
        appendLog(id, "Package install failed once. Repairing dpkg and retrying…")
        runLogged(c, id, repair)
        return runLogged(c, id, install)
    }

    fun ensureRuntime(c: Context, id: String, binary: String, packages: String): Boolean {
        if (binary.isBlank() || packages.isBlank()) return true
        prepareRootfs(c)
        if (binary == "node") return ensureNode(c, id)
        // Ubuntu Base ships python3 without venv/pip; existence of
        // the binary is not enough for Python templates.
        val probe = if (binary == "python3")
            "command -v python3 >/dev/null 2>&1 && python3 -c 'import venv, ensurepip' >/dev/null 2>&1"
            else "command -v $binary >/dev/null 2>&1"
        val check = shell(c, probe)
        check.inputStream.bufferedReader().readText()
        if (check.waitFor() == 0) return true
        appendLog(id, "Runtime $binary not found. Installing $packages (first deploy can take a few minutes)…")
        val ok = aptInstall(c, id, packages)
        appendLog(id, if (ok) "Runtime $binary installed." else "Runtime install failed for $packages.")
        return ok
    }

    // Run a package install script (chosen version) with output logged
    // under the package id so the Packages page can poll progress lines
    // even after the user switches pages and comes back.
    fun installScript(c: Context, id: String, script: String): Boolean {
        if (script.isBlank()) return false
        prepareRootfs(c)
        appendLog(id, "Installing…")
        val ok = runLogged(c, id, script)
        appendLog(id, if (ok) "Done." else "Install failed (see lines above).")
        return ok
    }

    // Ubuntu 24.04's apt nodejs is v18, too old for current Vite/React
    // builds, which need Node 20+. Install the official Node LTS
    // ARM64 tarball into /usr/local (checksum-verified), falling back to
    // apt nodejs+npm if the download fails.
    //
    // Existence is not health: extracting a Node tarball over an older
    // one (or mixing apt npm in /usr with tarball Node in /usr/local)
    // leaves stale files inside /usr/local/lib/node_modules/npm, and
    // npm then dies on every install with "Class extends value
    // undefined is not a constructor or null" while `command -v npm`
    // still succeeds. So probe node+npm for real (versions plus a
    // dry-run install, which loads npm's install machinery), and on
    // failure clean-reinstall the same major (22 when unknown/<20):
    // remove stale npm/corepack trees and binaries BEFORE extracting,
    // and drop the npm cache, which can be corrupt in the same way.
    fun ensureNode(c: Context, id: String): Boolean {
        val health = "command -v node >/dev/null && command -v npm >/dev/null && " +
            "node --version && npm --version && " +
            "d=\$(mktemp -d) && cd \$d && " +
            "printf '{\"name\":\"railhost-health\",\"version\":\"1.0.0\"}' > package.json && " +
            "npm install --dry-run --ignore-scripts --no-audit --no-fund >/dev/null 2>&1; " +
            "rc=\$?; cd /; rm -rf \$d; exit \$rc"
        val check = shell(c, health)
        val probe = check.inputStream.bufferedReader().readText().trim()
        if (check.waitFor() == 0) return true
        val major = Regex("v(\\d+)\\.").find(probe)?.groupValues?.get(1)?.toIntOrNull()
        val target = if (major != null && major >= 20) major else 22
        appendLog(id, "Node/npm check failed${if (probe.isBlank()) "" else " ($probe)"}. " +
            "Repairing with a clean Node $target install (stale npm files and npm cache removed)…")
        if (!aptInstall(c, id, "ca-certificates curl")) {
            appendLog(id, "Could not install download tools. Trying apt nodejs and npm…")
            runLogged(c, id, "rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack " +
                "/root/.npm/_cacache /root/.npm/_npx; rm -f /usr/local/bin/node /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack; hash -r")
            return aptInstall(c, id, "nodejs npm")
        }
        val cmd = "set -e; cd /tmp; " +
            "curl -fsSL -o SHASUMS256.txt https://nodejs.org/dist/latest-v$target.x/SHASUMS256.txt; " +
            "file=\$(grep 'linux-arm64.tar.gz\$' SHASUMS256.txt | awk '{print \$2}'); " +
            "curl -fsSL -O https://nodejs.org/dist/latest-v$target.x/\$file; " +
            "grep \" \$file\$\" SHASUMS256.txt | sha256sum -c -; " +
            "rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack " +
            "/root/.npm/_cacache /root/.npm/_npx; " +
            "rm -f /usr/local/bin/node /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack; " +
            "tar -xzf \$file -C /usr/local --strip-components=1; " +
            "rm -f \$file SHASUMS256.txt; hash -r; node --version; npm --version; " +
            "d=\$(mktemp -d); cd \$d; " +
            "printf '{\"name\":\"railhost-health\",\"version\":\"1.0.0\"}' > package.json; " +
            "npm install --dry-run --ignore-scripts --no-audit --no-fund; cd /; rm -rf \$d; " +
            "echo npm health check passed"
        if (runLogged(c, id, cmd)) {
            appendLog(id, "Node.js $target and npm repaired and verified.")
            return true
        }
        appendLog(id, "Node $target download/repair failed. Falling back to apt nodejs and npm…")
        runLogged(c, id, "rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack; " +
            "rm -f /usr/local/bin/node /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack; hash -r")
        val ok = aptInstall(c, id, "nodejs npm")
        appendLog(id, if (ok) "Node.js and npm installed from apt." else "Node.js install failed.")
        return ok
    }

    // Prepare an imported project before starting it, whichever stack
    // its files say it is (a Laravel app is PHP + Composer + a Vite
    // build; a Django app is Python + venv + collectstatic):
    //
    // - JS (package.json): install with the lockfile's manager
    //   (npm/yarn/pnpm). Deploy env carries NODE_ENV=production, under
    //   which plain installs omit devDependencies — so vite was
    //   missing and `npm run build` died with "vite: not found" while
    //   the deps marker was already touched, making every later deploy
    //   skip install and fail the same way. With a build script,
    //   install including dev, verify every devDependency and
    //   node_modules/.bin landed, and treat a marker with missing
    //   devDependencies as not installed so broken projects self-heal.
    // - PHP (composer.json): install Composer (phar, so it runs the
    //   chosen PHP) and common extensions when missing, then
    //   `composer install`. Dev packages only when APP_ENV is
    //   local/development/testing or COMPOSER_INCLUDE_DEV=1 — a
    //   tunnel-exposed production app should not ship phpunit/ignition.
    //   Laravel: storage dirs, .env from example, APP_KEY generation,
    //   optional migrate (RAILHOST_AUTO_MIGRATE=1).
    // - Python (requirements/pyproject/Pipfile): project .venv, pip
    //   install, one retry after apt build tools for native wheels.
    //   Django: collectstatic (warning only on failure — runserver
    //   still serves static in DEBUG), optional migrate.
    // - Native-module build tools (gcc/python3-dev/libpq-dev/...) are
    //   apt-installed only when a first install attempt fails, so the
    //   common path stays fast on the phone.
    fun prepareProject(c: Context, id: String, name: String, kind: String, env: Map<String, String> = emptyMap()): Boolean {
        if (kind == "Database") return true
        prepareRootfs(c)
        val dir = appDir(c, name)
        val markers = listOf("package.json", "composer.json", "requirements.txt",
            "pyproject.toml", "setup.py", "Pipfile", "manage.py", "artisan")
        if (markers.none { File(dir, it).exists() }) return true
        // A PHP/Python project can still carry package.json (Laravel
        // ships Vite). The JS step below assumes node+npm exist;
        // without this it died with "npm: not found" on a fresh
        // Ubuntu where only PHP had been installed.
        if (File(dir, "package.json").exists() && !ensureNode(c, id)) {
            appendLog(id, "Node.js is required by this project's " +
                "package.json but could not be installed.")
            return false
        }
        val safe = sanitizeName(name)
        val d = "${'$'}"
        val script = """
            set -e
            PS4='+ '
            set -x
            cd /root/apps/$safe
            export npm_config_cache=/root/.npm
            export npm_config_audit=false
            export npm_config_fund=false
            export NODE_OPTIONS=--max-old-space-size=1024
            export COMPOSER_HOME=/root/.composer
            export PIP_DISABLE_PIP_VERSION_CHECK=1
            mkdir -p /tmp /root/.npm /root/.composer

            apt_install() {
              echo "Installing system packages: ${d}@"
              export DEBIAN_FRONTEND=noninteractive
              apt-get -o APT::Sandbox::User=root update
              apt-get -o APT::Sandbox::User=root install -y --no-install-recommends "${d}@"
            }
            install_build_tools() {
              apt_install build-essential python3-dev libffi-dev libssl-dev libpq-dev default-libmysqlclient-dev pkg-config git unzip
            }

            # ---------- JavaScript: npm / yarn / pnpm ----------
            if [ -f package.json ]; then
              pm=npm
              if [ -f pnpm-lock.yaml ]; then pm=pnpm;
              elif [ -f yarn.lock ]; then pm=yarn;
              elif command -v node >/dev/null 2>&1; then
                declared=${d}(node -e "const p=require('./package.json');process.stdout.write((p.packageManager||'').split('@')[0])" 2>/dev/null || true)
                case "${d}declared" in pnpm|yarn|npm) pm=${d}declared ;; esac
              fi
              if ! command -v "${d}pm" >/dev/null 2>&1; then
                echo "Installing ${d}pm..."
                corepack enable "${d}pm" 2>/dev/null || npm install -g "${d}pm"
                hash -r
              fi
              has_build=0
              if node -e "process.exit(require('./package.json').scripts && require('./package.json').scripts.build ? 0 : 1)"; then
                has_build=1
              fi
              missing_dev=""
              if [ "${d}has_build" = 1 ]; then
                missing_dev=${d}(node -e "const fs=require('fs');const p=require('./package.json');const dv=Object.keys(p.devDependencies||{});const m=dv.filter(k=>!fs.existsSync('node_modules/'+k));if(dv.length&&!fs.existsSync('node_modules/.bin'))m.push('node_modules/.bin');process.stdout.write(m.join(', '))" || echo unknown)
              fi
              js_install() {
                if [ "${d}has_build" = 1 ]; then
                  case "${d}pm" in
                    pnpm) pnpm install --prod=false --frozen-lockfile || pnpm install --prod=false --no-frozen-lockfile ;;
                    yarn) yarn install --production=false --frozen-lockfile 2>/dev/null || yarn install --immutable 2>/dev/null || yarn install --production=false ;;
                    *) npm install --include=dev --no-audit --no-fund ;;
                  esac
                else
                  case "${d}pm" in
                    pnpm) pnpm install --prod --frozen-lockfile || pnpm install --prod --no-frozen-lockfile ;;
                    yarn) yarn install --production=true --frozen-lockfile 2>/dev/null || yarn install --immutable 2>/dev/null || yarn install --production=true ;;
                    *) npm install --no-audit --no-fund ;;
                  esac
                fi
              }
              # A corrupt npm cache or half-written node_modules (proot
              # hardlink limits, killed install) makes every retry fail
              # identically. On failure: drop cache + node_modules and
              # retry once before resorting to native build tools.
              repair_js_cache() {
                echo "Install failed; cleaning ${d}pm cache and node_modules, then retrying..."
                case "${d}pm" in
                  pnpm) pnpm store prune 2>/dev/null || true ;;
                  yarn) yarn cache clean 2>/dev/null || true ;;
                  *) npm cache clean --force 2>/dev/null || true; rm -rf /root/.npm/_cacache /root/.npm/_npx ;;
                esac
                rm -rf node_modules
                rm -f .railhost-deps-ok
              }
              needs_install=0
              if [ ! -f .railhost-deps-ok ] || [ package.json -nt .railhost-deps-ok ] || [ ! -d node_modules ]; then
                needs_install=1
              fi
              for lock in package-lock.json yarn.lock pnpm-lock.yaml; do
                if [ -f "${d}lock" ] && [ "${d}lock" -nt .railhost-deps-ok ]; then needs_install=1; fi
              done
              if [ -n "${d}missing_dev" ]; then
                echo "Build devDependencies missing: ${d}missing_dev"
                needs_install=1
              fi
              if [ "${d}needs_install" = 1 ]; then
                rm -f .railhost-deps-ok
                if [ "${d}has_build" = 1 ]; then
                  echo "Installing ${d}pm dependencies including devDependencies for the build (first deploy can take a few minutes)..."
                else
                  echo "Installing ${d}pm dependencies (first deploy can take a few minutes)..."
                fi
                js_install || { repair_js_cache; js_install; } || { echo "Install still failing; adding native build tools and retrying..."; install_build_tools; js_install; }
                if [ "${d}has_build" = 1 ]; then
                  missing_dev=${d}(node -e "const fs=require('fs');const p=require('./package.json');const dv=Object.keys(p.devDependencies||{});const m=dv.filter(k=>!fs.existsSync('node_modules/'+k));if(dv.length&&!fs.existsSync('node_modules/.bin'))m.push('node_modules/.bin');process.stdout.write(m.join(', '))" || echo unknown)
                  if [ -n "${d}missing_dev" ]; then
                    echo "devDependencies still missing after install: ${d}missing_dev"
                    exit 1
                  fi
                  echo "devDependencies verified in node_modules (bin: ${d}(ls node_modules/.bin 2>/dev/null | tr '\n' ' '))"
                fi
                touch .railhost-deps-ok
              else
                echo "${d}pm dependencies already installed."
              fi
              if [ "${d}has_build" = 1 ]; then
                # Rebuild when output is missing OR any source,
                # lockfile, or build config is newer than the last
                # successful build marker. Skipping on output
                # existence alone served stale builds after edits.
                needs_build=0
                if [ ! -f .railhost-build-ok ]; then needs_build=1; fi
                if [ ! -f dist/index.html ] && [ ! -f public/build/manifest.json ] && [ ! -f .next/BUILD_ID ] && [ ! -f .output/server/index.mjs ] && [ ! -f build/index.html ]; then
                  needs_build=1
                fi
                if [ "${d}needs_build" = 0 ]; then
                  for f in package.json package-lock.json yarn.lock pnpm-lock.yaml vite.config.js vite.config.ts webpack.config.js next.config.js next.config.mjs tsconfig.json; do
                    if [ -f "${d}f" ] && [ "${d}f" -nt .railhost-build-ok ]; then needs_build=1; fi
                  done
                  for dir in src app pages components public resources lib styles; do
                    if [ -d "${d}dir" ] && [ -n "${d}(find "${d}dir" -type f -newer .railhost-build-ok -print -quit 2>/dev/null)" ]; then
                      needs_build=1
                    fi
                  done
                fi
                if [ "${d}needs_install" = 1 ]; then needs_build=1; fi
                if [ "${d}needs_build" = 0 ] && [ -n "${d}(find . -maxdepth 1 -type f -newer .railhost-build-ok ! -name '.railhost-*' -print -quit 2>/dev/null)" ]; then
                  needs_build=1
                fi
                if [ "${d}needs_build" = 1 ]; then
                  echo "Source or config changed since last build. Running ${d}pm run build..."
                  rm -f .railhost-build-ok
                  "${d}pm" run build
                  touch .railhost-build-ok
                else
                  echo "Build output is newer than source. Skipping build."
                fi
              fi
            fi

            # ---------- PHP: Composer (+ Laravel) ----------
            if [ -f composer.json ]; then
              php_ver=${d}(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
              missing_ext=""
              for ext in mbstring dom curl zip gd intl bcmath pdo_mysql pdo_sqlite pdo_pgsql; do
                if ! php -m | grep -qi "^${d}ext${d}"; then missing_ext="${d}missing_ext ${d}ext"; fi
              done
              if [ -n "${d}missing_ext" ]; then
                echo "PHP extensions missing:${d}missing_ext"
                apt_install "php${d}php_ver-mbstring" "php${d}php_ver-xml" "php${d}php_ver-curl" "php${d}php_ver-zip" "php${d}php_ver-gd" "php${d}php_ver-intl" "php${d}php_ver-bcmath" "php${d}php_ver-mysql" "php${d}php_ver-sqlite3" "php${d}php_ver-pgsql" unzip git
              fi
              if ! command -v composer >/dev/null 2>&1; then
                echo "Installing Composer..."
                command -v curl >/dev/null 2>&1 || apt_install ca-certificates curl
                curl -fsSL -o /usr/local/bin/composer https://getcomposer.org/composer-stable.phar
                chmod +x /usr/local/bin/composer
                hash -r
              fi
              composer_mode=no-dev
              case "${d}APP_ENV" in local|development|testing) composer_mode=dev ;; esac
              if [ "${d}COMPOSER_INCLUDE_DEV" = 1 ]; then composer_mode=dev; fi
              needs_composer=0
              if [ ! -f vendor/autoload.php ] || [ ! -f .railhost-composer-ok ]; then needs_composer=1; fi
              if [ composer.json -nt .railhost-composer-ok ]; then needs_composer=1; fi
              if [ -f composer.lock ] && [ composer.lock -nt .railhost-composer-ok ]; then needs_composer=1; fi
              if [ -f .railhost-composer-ok ] && [ "${d}(cat .railhost-composer-ok)" != "${d}composer_mode" ]; then needs_composer=1; fi
              if [ "${d}needs_composer" = 1 ]; then
                rm -f .railhost-composer-ok
                dev_flag=--no-dev
                if [ "${d}composer_mode" = dev ]; then dev_flag=""; fi
                echo "Running composer install (${d}composer_mode)..."
                composer install --no-interaction --prefer-dist --optimize-autoloader ${d}dev_flag || { echo "Composer install failed; adding build tools and retrying..."; install_build_tools; composer install --no-interaction --prefer-dist --optimize-autoloader ${d}dev_flag; }
                if [ ! -f vendor/autoload.php ]; then
                  echo "vendor/autoload.php missing after composer install"
                  exit 1
                fi
                printf %s "${d}composer_mode" > .railhost-composer-ok
              else
                echo "Composer dependencies already installed (${d}composer_mode)."
              fi
              if [ -f artisan ]; then
                mkdir -p storage/framework/sessions storage/framework/views storage/framework/cache bootstrap/cache
                chmod -R u+rwX storage bootstrap/cache 2>/dev/null || true
                if [ ! -f .env ] && [ -f .env.example ]; then cp .env.example .env; fi
                if [ -z "${d}APP_KEY" ] && ! grep -q '^APP_KEY=base64:' .env 2>/dev/null; then
                  echo "Generating Laravel APP_KEY..."
                  grep -q '^APP_KEY=' .env 2>/dev/null || echo 'APP_KEY=' >> .env
                  php artisan key:generate --force || echo "Warning: APP_KEY generation failed; set APP_KEY in Variables."
                fi
                php artisan config:clear >/dev/null 2>&1 || true
                if [ "${d}RAILHOST_AUTO_MIGRATE" = 1 ]; then
                  echo "Running Laravel migrations (RAILHOST_AUTO_MIGRATE=1)..."
                  php artisan migrate --force
                fi
              fi
            fi

            # ---------- Python: venv + pip (+ Django) ----------
            if [ -f requirements.txt ] || [ -f pyproject.toml ] || [ -f setup.py ] || [ -f Pipfile ]; then
              needs_pip=0
              if [ ! -x .venv/bin/python ] || [ ! -f .railhost-pip-ok ]; then needs_pip=1; fi
              for f in requirements.txt pyproject.toml setup.py Pipfile Pipfile.lock; do
                if [ -f "${d}f" ] && [ "${d}f" -nt .railhost-pip-ok ]; then needs_pip=1; fi
              done
              if [ "${d}needs_pip" = 1 ]; then
                rm -f .railhost-pip-ok
                if [ ! -x .venv/bin/python ]; then
                  echo "Creating Python venv (.venv)..."
                  python3 -m venv .venv || { apt_install python3-venv python3-pip; python3 -m venv .venv; }
                  .venv/bin/pip install --upgrade pip setuptools wheel
                fi
                pip_install() {
                  if [ -f requirements.txt ]; then
                    .venv/bin/pip install -r requirements.txt
                  elif [ -f Pipfile ]; then
                    .venv/bin/pip install pipenv
                    PIPENV_VENV_IN_PROJECT=1 .venv/bin/pipenv sync
                  else
                    .venv/bin/pip install .
                  fi
                }
                echo "Installing Python dependencies into .venv..."
                pip_install || { echo "pip install failed; adding native build tools and retrying..."; install_build_tools; pip_install; }
                .venv/bin/pip check || echo "Warning: pip check reported dependency conflicts (see above)."
                touch .railhost-pip-ok
              else
                echo "Python dependencies already installed in .venv."
              fi
            fi
            if [ -f manage.py ]; then
              py=python3
              if [ -x .venv/bin/python ]; then py=.venv/bin/python; fi
              echo "Django: collectstatic..."
              "${d}py" manage.py collectstatic --noinput || echo "Warning: collectstatic failed (STATIC_ROOT unset or settings error). runserver still serves static files in DEBUG; fix STATIC_ROOT for production static."
              if [ "${d}RAILHOST_AUTO_MIGRATE" = 1 ]; then
                echo "Running Django migrations (RAILHOST_AUTO_MIGRATE=1)..."
                "${d}py" manage.py migrate --noinput
              fi
              "${d}py" manage.py check || echo "Warning: Django system check reported problems (see above)."
            fi
            echo "Project prepared."
        """.trimIndent()
        appendLog(id, "Preparing $kind project $safe…")
        val ok = runLogged(c, id, script, env)
        appendLog(id, if (ok) "Project $safe prepared." else "Project preparation failed for $safe. See logs above.")
        return ok
    }

    // Healthcheck probe. Default path "/": any HTTP response proves
    // the app is answering (many APIs 404 on /). A custom healthcheck
    // path is strict: only 2xx/3xx counts as healthy, so a 500 from
    // the health endpoint is a real failure, not a pass.
    fun probe(port: Int, path: String, tcpOnly: Boolean,
              strict: Boolean = false): Boolean {
        if (port <= 0) return true
        return runCatching {
            Socket().use { socket ->
                socket.connect(java.net.InetSocketAddress("127.0.0.1", port), 1500)
                if (tcpOnly) return@use true
                socket.soTimeout = 2000
                val req = "GET ${if (path.startsWith("/")) path else "/$path"} HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n"
                socket.getOutputStream().write(req.toByteArray())
                val buf = ByteArray(128)
                val n = socket.getInputStream().read(buf)
                if (n <= 0) return@use false
                val head = String(buf, 0, n)
                if (!head.startsWith("HTTP/")) return@use false
                if (!strict) return@use true
                val status = head.split(" ").getOrNull(1)?.toIntOrNull() ?: 0
                status in 200..399
            }
        }.getOrDefault(false)
    }

    // Resident memory (RSS) of everything belonging to a service:
    // the tracked PRoot process tree plus orphan guest processes
    // whose cwd/cmdline points into the service folder. This is what
    // the memory limit is enforced against; shared pages are counted
    // per process, so it is an upper bound, labelled as RSS in the UI.
    fun serviceMemoryMb(c: Context, id: String, name: String): Double {
        val pids = mutableSetOf<Int>()
        processes[id]?.let { root ->
            val rootPid = pidOf(root)
            if (rootPid > 0) {
                val children = mutableMapOf<Int, MutableList<Int>>()
                for (pid in allPids()) children.getOrPut(ppidOf(pid)) { mutableListOf() } += pid
                fun walk(pid: Int) { pids += pid; children[pid]?.forEach { walk(it) } }
                walk(rootPid)
            }
        }
        for (pid in allPids()) if (belongsToService(c, pid, name)) pids += pid
        var kb = 0L
        for (pid in pids) {
            val rss = runCatching {
                File("/proc/$pid/status").readLines()
                    .firstOrNull { it.startsWith("VmRSS:") }
                    ?.split(Regex("\\s+"))?.getOrNull(1)?.toLongOrNull()
            }.getOrNull() ?: 0L
            kb += rss
        }
        return kb / 1024.0
    }

    fun shell(c: Context, command: String, env: Map<String, String> = emptyMap()): Process {
        val root = rootfs(c)
        prepareRootfs(c)
        val pb = ProcessBuilder(
            File(nativeDir(c), "libproot.so").absolutePath,
            "--link2symlink", "--kill-on-exit",
            "-r", root.absolutePath, "-0",
            "-b", "/dev", "-b", "/proc", "-b", "/sys",
            "-b", "${File(c.filesDir, "tmp").absolutePath}:/tmp",
            "-w", "/root", "/bin/sh", "-lc", command
        )
        // Guest variables must never reach the host PRoot process:
        // a service variable like LD_PRELOAD or PROOT_LOADER would
        // otherwise be loaded by the native host binary itself.
        // Denylist loader/PRoot/Android host keys, then re-assert
        // every host value after merging the guest environment.
        val hostEnvKeys = setOf("PATH", "HOME", "USER", "LOGNAME",
            "TMPDIR", "HOSTNAME")
        for ((k, v) in env) {
            val key = k.uppercase()
            if (key in hostEnvKeys || key.startsWith("LD_") ||
                key.startsWith("PROOT_") || key.startsWith("DYLD_") ||
                key.startsWith("ANDROID_")) continue
            pb.environment()[k] = v
        }
        pb.environment()["PROOT_LOADER"] = File(nativeDir(c), "libproot-loader.so").absolutePath
        pb.environment()["PROOT_TMP_DIR"] = prootTmpDir(c).absolutePath
        pb.environment()["HOME"] = "/root"; pb.environment()["USER"] = "root"; pb.environment()["LOGNAME"] = "root"; pb.environment()["PATH"] = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
        pb.environment()["TMPDIR"] = "/tmp"
        pb.environment()["HOSTNAME"] = "railhost"
        pb.environment()["PYTHONUNBUFFERED"] = "1"
        pb.redirectErrorStream(true)
        return pb.start()
    }


    // ---- Single-instance process control ----
    // Redeploy used to spawn a second copy while the previous Node.js service
    // process (tracked, or orphaned after the app process restarted) still
    // held port 3000, so every new copy died with EADDRINUSE. Before any
    // start we now kill the previous process tree AND any orphan that
    // belongs to this service, then wait until the port is actually free.
    private val startLock = Any()

    private fun pidOf(p: Process): Int = runCatching {
        val f = p.javaClass.getDeclaredField("pid"); f.isAccessible = true; f.getInt(p)
    }.getOrDefault(-1)

    private fun allPids(): List<Int> = File("/proc").listFiles()
        ?.mapNotNull { it.name.toIntOrNull() } ?: emptyList()

    private fun ppidOf(pid: Int): Int = runCatching {
        val stat = File("/proc/$pid/stat").readText()
        stat.substring(stat.lastIndexOf(')') + 2).split(' ')[1].toInt()
    }.getOrDefault(-1)

    private fun cmdlineOf(pid: Int): String = runCatching {
        File("/proc/$pid/cmdline").readBytes().toString(Charsets.UTF_8).replace('\u0000', ' ')
    }.getOrDefault("")

    private fun cwdOf(pid: Int): String = runCatching {
        java.nio.file.Files.readSymbolicLink(File("/proc/$pid/cwd").toPath()).toString()
    }.getOrDefault("")

    // A process belongs to this service when its command line or working
    // directory points into the service folder inside the rootfs. This
    // catches the proot parent (command string) and the guest child
    // (e.g. "node server.mjs" with cwd .../ubuntu/root/apps/my-app).
    private fun belongsToService(c: Context, pid: Int, name: String): Boolean {
        if (name.isBlank() || pid <= 0 || pid == android.os.Process.myPid()) return false
        val safe = sanitizeName(name)
        val cmd = cmdlineOf(pid)
        if (cmd.contains("/root/apps/$safe/") || cmd.contains("/root/apps/$safe ") ||
            cmd.trimEnd().endsWith("/root/apps/$safe") ||
            cmd.contains("/root/data/$safe/") || cmd.contains("/root/data/$safe ") ||
            cmd.trimEnd().endsWith("/root/data/$safe")) return true
        val cwd = cwdOf(pid)
        return cwd.endsWith("/root/apps/$safe") || cwd.contains("/root/apps/$safe/") ||
            cwd.endsWith("/root/data/$safe") || cwd.contains("/root/data/$safe/")
    }

    private fun killTree(rootPid: Int) {
        if (rootPid <= 0 || rootPid == android.os.Process.myPid()) return
        val children = mutableMapOf<Int, MutableList<Int>>()
        for (pid in allPids()) children.getOrPut(ppidOf(pid)) { mutableListOf() }.add(pid)
        val order = mutableListOf<Int>()
        fun walk(pid: Int) { children[pid]?.forEach { walk(it) }; order += pid }
        walk(rootPid)
        // Children first, SIGTERM then SIGKILL for anything still alive.
        for (pid in order) runCatching { android.os.Process.sendSignal(pid, 15) }
        val deadline = System.currentTimeMillis() + 1500
        while (System.currentTimeMillis() < deadline &&
            order.any { File("/proc/$it").exists() }) Thread.sleep(100)
        for (pid in order) if (File("/proc/$pid").exists())
            runCatching { android.os.Process.sendSignal(pid, 9) }
    }

    private fun listeningInodes(port: Int): Set<String> {
        val hex = "%04X".format(port); val inodes = mutableSetOf<String>()
        for (f in listOf("/proc/net/tcp", "/proc/net/tcp6")) {
            runCatching {
                File(f).readLines().drop(1).forEach { line ->
                    val parts = line.trim().split(Regex("\\s+"))
                    // local_address is IP:PORT(hex), state 0A = LISTEN, inode idx 9
                    if (parts.size > 9 && parts[1].endsWith(":$hex") && parts[3] == "0A")
                        inodes += parts[9]
                }
            }
        }
        return inodes
    }

    private fun portOwnerPids(port: Int): List<Int> {
        if (port <= 0) return emptyList()
        val inodes = listeningInodes(port); if (inodes.isEmpty()) return emptyList()
        val owners = mutableListOf<Int>()
        for (pid in allPids()) {
            val fds = File("/proc/$pid/fd").listFiles() ?: continue
            val hit = fds.any { fd -> runCatching {
                val target = java.nio.file.Files.readSymbolicLink(fd.toPath()).toString()
                target.startsWith("socket:[") && target.removePrefix("socket:[")
                    .removeSuffix("]") in inodes
            }.getOrDefault(false) }
            if (hit) owners += pid
        }
        return owners
    }

    fun isPortFree(port: Int): Boolean = portFree(port)

    private fun portFree(port: Int): Boolean {
        if (port <= 0) return true
        if (listeningInodes(port).isNotEmpty()) return false
        return runCatching {
            Socket().use { it.connect(java.net.InetSocketAddress("127.0.0.1", port), 300); false }
        }.getOrDefault(true)
    }

    fun isRunning(c: Context, id: String, name: String, port: Int): Boolean {
        if (processes[id]?.isAlive == true) return true
        // Truthful status after an app restart: an orphaned service process
        // still listening on the port is running, even untracked.
        return portOwnerPids(port).any { belongsToService(c, it, name) }
    }

    // Stop the tracked process, its whole tree, and any orphan belonging to
    // this service; then wait until the port is free. Returns true when the
    // port is free (or no port). A port held by an unrelated app is left
    // alone and reported by returning false.
    fun stopService(c: Context, id: String, name: String, port: Int): Boolean {
        stopProxy(id)
        processes.remove(id)?.let { p ->
            killTree(pidOf(p))
            runCatching { p.destroy() }
            if (p.isAlive) runCatching { p.destroyForcibly() }
        }
        startedAt.remove(id)
        // Orphans: previous copies that outlived the app process / tracking.
        for (pid in allPids()) {
            if (belongsToService(c, pid, name)) {
                appendLog(id, "Stopping previous $name process (pid $pid) before redeploy…")
                killTree(pid)
            }
        }
        for (pid in portOwnerPids(port)) {
            if (belongsToService(c, pid, name)) killTree(pid)
        }
        val deadline = System.currentTimeMillis() + 5000
        while (!portFree(port) && System.currentTimeMillis() < deadline) Thread.sleep(150)
        val free = portFree(port)
        if (!free) appendLog(id,
            "Port $port is still in use by another process; not starting a duplicate.")
        return free
    }

    fun startGeneric(c: Context, id: String, name: String, port: Int,
                     command: String, env: Map<String, String>, proxyPort: Int = 0): Boolean {
        // Single-instance guard: concurrent deploys of the same service
        // serialize here, and the previous instance is always stopped first.
        synchronized(startLock) {
            if (!stopService(c, id, name, port)) return false
            return runCatching {
                val p = shell(c, command, env)
                processes[id] = p; startedAt[id] = System.currentTimeMillis()
                if (proxyPort > 0 && ensureProxy(id, port, proxyPort) == 0) {
                    appendLog(id, "Public proxy port $proxyPort could not be bound; " +
                        "the service URL would not answer, so this deploy fails.")
                    processes.remove(id); killTree(pidOf(p))
                    runCatching { p.destroyForcibly() }
                    return@runCatching false
                }
                exitCodes.remove(id)
                Thread { runCatching { streamLogs(id, p.inputStream) } }.start()
                Thread {
                    val code = runCatching { p.waitFor() }.getOrDefault(-1)
                    if (processes[id] === p) {
                        exitCodes[id] = code
                        appendLog(id, "Process exited with code $code.")
                    }
                }.start()
                true
            }.getOrDefault(false)
        }
    }
    fun stopGeneric(id: String) {
        stopProxy(id)
        processes.remove(id)?.let { p -> killTree(pidOf(p)); runCatching { p.destroy() }
            if (p.isAlive) runCatching { p.destroyForcibly() } }
        startedAt.remove(id)
    }

    // ---- Full service deletion + orphan cleanup ----
    // Deleting a service used to remove only the Dart list entry. The
    // project folder, data folder, .env and any orphan process
    // stayed in Ubuntu, so re-importing the project silently became
    // my-app-2 and the ghost kept its port/name. Delete now removes
    // everything the service owned; orphanScan finds leftovers from
    // older versions so they can be cleaned explicitly.
    private fun deleteTree(f: File): Boolean {
        if (!f.exists() && !java.nio.file.Files.isSymbolicLink(f.toPath())) return true
        runCatching {
            f.walkBottomUp().forEach { x ->
                x.setWritable(true, false); x.setReadable(true, false)
                if (x.isDirectory) x.setExecutable(true, false)
            }
        }
        return f.deleteRecursively() || !f.exists()
    }
    // The .railhost.local local domain was removed (the phone browser
    // could not resolve it). Delete/rename/orphan cleanup still strip
    // every stale entry it wrote into Ubuntu /etc/hosts.
    private fun removeStaleLocalDomains(c: Context) {
        runCatching {
            val hosts = File(rootfs(c), "etc/hosts")
            if (hosts.exists()) hosts.writeText(
                hosts.readLines().filterNot { it.contains(".railhost.local") }
                    .joinToString("\n") + "\n")
        }
    }
    // Quick tunnels run under per-provider ids and the custom-domain
    // tunnel under its own id; stopping only the legacy "tunnel-<id>"
    // left public URLs alive after delete/rename.
    private fun stopExposureProcesses(c: Context, id: String, safe: String) {
        for (tid in listOf("tunnel-$id", "tunnel-$id-cloudflare",
                "tunnel-$id-localhost.run", "tunnel-$id-ngrok")) {
            stopService(c, tid, "tunnel-$safe", 0)
            logs.remove(tid)
        }
        stopService(c, "custom-$id", "custom-$safe", 0)
        logs.remove("custom-$id")
    }
    fun deleteServiceFully(c: Context, id: String, name: String,
                           port: Int): Map<String, Any?> {
        val safe = sanitizeName(name)
        // Tunnels first, then the service and every orphan copy of it.
        stopExposureProcesses(c, id, safe)
        val portFree = stopService(c, id, safe, port)
        stopProxy(id); proxyIn.remove(id); proxyOut.remove(id)
        logs.remove(id); startedAt.remove(id)
        val appDeleted = deleteTree(File(rootfs(c), "root/apps/$safe"))
        val dataDeleted = deleteTree(File(rootfs(c), "root/data/$safe"))
        removeStaleLocalDomains(c)
        runCatching { File(rootfs(c), "tmp/pgpass-$safe").delete() }
        return mapOf("ok" to (appDeleted && dataDeleted),
            "appDeleted" to appDeleted, "dataDeleted" to dataDeleted,
            "portFree" to portFree, "name" to safe)
    }
    // Rename moves the service's folders with it: stop process/tunnel/
    // proxy, move /root/apps/<old> and /root/data/<old> to the new name,
    // Refuses when a target
    // folder already exists, so rename can never merge two projects.
    fun renameServiceFully(c: Context, id: String, oldName: String,
                           newName: String, port: Int): Map<String, Any?> {
        val oldSafe = sanitizeName(oldName)
        val newSafe = sanitizeName(newName)
        if (oldSafe == newSafe) return mapOf("ok" to true, "name" to newSafe)
        val pairs = listOf("root/apps" to "app", "root/data" to "data").map { (rel, _) ->
            File(rootfs(c), "$rel/$oldSafe") to File(rootfs(c), "$rel/$newSafe")
        }
        for ((from, to) in pairs) {
            if (to.exists() && (to.list()?.isNotEmpty() == true)) {
                return mapOf("ok" to false, "name" to oldSafe,
                    "error" to "Folder ${to.name} already exists in Ubuntu; rename refused.")
            }
        }
        stopExposureProcesses(c, id, oldSafe)
        stopService(c, id, oldSafe, port)
        stopProxy(id)
        startedAt.remove(id)
        val moved = mutableListOf<Pair<File, File>>()
        for ((from, to) in pairs) {
            if (!from.exists()) continue
            to.parentFile?.mkdirs()
            if (to.exists()) deleteTree(to) // empty placeholder only
            var okMove = from.renameTo(to)
            if (!okMove) {
                // Cross-device fallback: copy then delete.
                val copied = runCatching {
                    from.copyRecursively(to, overwrite = false) }.isSuccess
                okMove = copied && deleteTree(from)
            }
            if (!okMove) {
                // Roll back folders already moved so rename is
                // all-or-nothing, never half-renamed.
                for ((doneFrom, doneTo) in moved.reversed()) {
                    if (!doneTo.renameTo(doneFrom)) {
                        runCatching {
                            doneTo.copyRecursively(doneFrom, overwrite = false)
                            deleteTree(doneTo)
                        }
                    }
                }
                return mapOf("ok" to false, "name" to oldSafe,
                    "error" to "Could not move ${from.name} folder; " +
                        "rename rolled back.")
            }
            moved += from to to
        }
        removeStaleLocalDomains(c)
        return mapOf("ok" to true, "name" to newSafe)
    }
    private fun orphanNames(c: Context, known: Set<String>): List<String> {
        val knownSafe = known.map { sanitizeName(it) }.toSet()
        val names = sortedSetOf<String>()
        for (rel in listOf("root/apps", "root/data")) {
            File(rootfs(c), rel).listFiles()?.forEach { f ->
                if (f.isDirectory && f.name !in knownSafe &&
                    (f.list()?.isNotEmpty() == true)) names += f.name
            }
        }
        return names.toList()
    }
    fun orphanScan(c: Context, known: Set<String>): List<Map<String, Any?>> =
        orphanNames(c, known).map { name ->
            mapOf<String, Any?>("name" to name,
                "appPath" to "/root/apps/$name",
                "dataPath" to "/root/data/$name",
                "appExists" to File(rootfs(c), "root/apps/$name").exists(),
                "dataExists" to File(rootfs(c), "root/data/$name").exists(),
                "running" to allPids().any { belongsToService(c, it, name) })
        }
    fun cleanupOrphans(c: Context, known: Set<String>,
                       only: Set<String> = emptySet()): Map<String, Any?> {
        val removed = mutableListOf<String>()
        // Safety: only folders with no matching service are ever removed,
        // and when the UI passes a selection, only that selection.
        val targets = orphanNames(c, known)
            .filter { only.isEmpty() || it in only.map { n -> sanitizeName(n) } }
        for (name in targets) {
            stopService(c, "orphan-$name", name, 0)
            val a = deleteTree(File(rootfs(c), "root/apps/$name"))
            val d = deleteTree(File(rootfs(c), "root/data/$name"))
            if (a && d) removed += name
            logs.remove("orphan-$name")
        }
        removeStaleLocalDomains(c)
        return mapOf("ok" to true, "removed" to removed)
    }

    // ---- Project import / service files (SAF picker -> rootfs) ----
    // Live import progress: stage, files done/total, bytes done/total,
    // current file. Reported to Dart, rendered from the Store so it
    // survives page switches. Cancel is a flag the copy loops check.
    @Volatile var importCancelled = false
    @Volatile var importProgress: ((Map<String, Any?>) -> Unit)? = null
    class ImportCancelled : Exception("Import cancelled")
    private fun reportImport(stage: String, filesDone: Long, filesTotal: Long,
                             bytesDone: Long, bytesTotal: Long, current: String = "") {
        importProgress?.invoke(mapOf("stage" to stage, "filesDone" to filesDone,
            "filesTotal" to filesTotal, "bytesDone" to bytesDone,
            "bytesTotal" to bytesTotal, "current" to current))
    }
    private fun checkImportCancelled() { if (importCancelled) throw ImportCancelled() }
    private fun copyWithProgress(input: java.io.InputStream, out: FileOutputStream,
                                 onBytes: (Long) -> Unit): Long {
        val buf = ByteArray(65536); var total = 0L
        while (true) {
            checkImportCancelled()
            val n = input.read(buf); if (n < 0) break
            out.write(buf, 0, n); total += n; onBytes(total)
        }
        return total
    }
    private fun uriSize(c: Context, uri: Uri): Long {
        c.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use {
            if (it.moveToFirst() && !it.isNull(0)) return it.getLong(0)
        }
        return 0L
    }
    // A failed/cancelled NEW import leaves no half-copied service folder;
    // an upload into an existing service keeps what already copied.
    private fun <T> importGuard(args: Map<String, Any?>, dest: File, block: () -> T): T {
        try { return block() } catch (e: Exception) {
            if ((args["service"] as? String).isNullOrBlank()) dest.deleteRecursively()
            throw e
        }
    }

    fun sanitizeName(raw: String): String =
        raw.lowercase().replace(Regex("[^a-z0-9-]+"), "-").trim('-').ifBlank { "my-app" }

    fun appDir(c: Context, service: String): File {
        val base = File(rootfs(c), "root/apps")
        val dir = File(base, sanitizeName(service))
        check(dir.canonicalPath.startsWith(base.canonicalPath)) { "Invalid service name" }
        return dir
    }

    private fun safeChild(base: File, rel: String): File {
        val f = File(base, rel)
        check(f.canonicalPath == base.canonicalPath ||
            f.canonicalPath.startsWith(base.canonicalPath + File.separator)) { "Unsafe path: $rel" }
        return f
    }

    private fun displayName(c: Context, uri: Uri): String {
        c.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) return it.getString(0) ?: "project"
        }
        return uri.lastPathSegment?.substringAfterLast('/') ?: "project"
    }

    private fun destFor(c: Context, args: Map<String, Any?>, suggested: String): Pair<File, String> {
        prepareRootfs(c)
        val existing = args["service"] as? String
        if (!existing.isNullOrBlank()) {
            val dir = if (args["root"] == "data") volumeDir(c, existing)
                else appDir(c, existing)
            dir.mkdirs(); return dir to sanitizeName(existing)
        }
        val preferred = (args["name"] as? String)?.takeIf { it.isNotBlank() } ?: suggested
        var name = sanitizeName(preferred.substringBeforeLast('.'))
        var dir = appDir(c, name); var i = 2
        val known = (args["knownServices"] as? List<*>)?.map { sanitizeName(it.toString()) }?.toSet()
        while (dir.exists() && (dir.list()?.isNotEmpty() == true)) {
            if (known != null && name !in known) {
                // Ghost folder from a deleted service (older versions left
                // it behind): move it aside instead of silently importing
                // as name-2, so the project keeps its real name.
                val stamp = System.currentTimeMillis()
                val trash = File(rootfs(c), "root/.railhost-trash/$name-$stamp")
                trash.parentFile?.mkdirs()
                runCatching { dir.renameTo(trash) }
                val dataDir = File(rootfs(c), "root/data/$name")
                if (dataDir.exists()) runCatching {
                    dataDir.renameTo(File(rootfs(c), "root/.railhost-trash/$name-data-$stamp")) }
                break
            }
            name = "${sanitizeName(preferred.substringBeforeLast('.'))}-${i++}"; dir = appDir(c, name)
        }
        dir.mkdirs(); return dir to name
    }

    private fun subDir(c: Context, args: Map<String, Any?>, suggested: String): Pair<File, String> {
        val (base, name) = destFor(c, args, suggested)
        val sub = (args["path"] as? String) ?: ""
        val dir = if (sub.isBlank()) base else safeChild(base, sub)
        dir.mkdirs(); return dir to name
    }

    fun importTree(c: Context, treeUri: Uri, args: Map<String, Any?>): Map<String, Any?> {
        val rootId = DocumentsContract.getTreeDocumentId(treeUri)
        val suggested = queryDocName(c, treeUri, rootId) ?: "my-app"
        val (dest, name) = subDir(c, args, suggested)
        return importGuard(args, dest) {
            reportImport("Scanning folder", 0, 0, 0, 0, suggested)
            val entries = mutableListOf<Triple<String, String, Long>>()
            scanTree(c, treeUri, rootId, "", entries, 0)
            val totalBytes = entries.sumOf { it.third }
            check(entries.size <= 20000 && totalBytes <= 1_000_000_000L) {
                "Project is too large to import (limit 1 GB / 20000 files)" }
            val stats = longArrayOf(0, 0)
            for ((docId, rel, _) in entries) {
                checkImportCancelled()
                val target = safeChild(dest, rel)
                target.parentFile?.mkdirs()
                val uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                val base = stats[1]
                c.contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(target).use { out ->
                        stats[1] += copyWithProgress(input, out) { n ->
                            reportImport("Copying folder", stats[0], entries.size.toLong(),
                                base + n, totalBytes, rel) }
                    }
                } ?: error("Could not read $rel")
                stats[0]++
                reportImport("Copying folder", stats[0], entries.size.toLong(),
                    stats[1], totalBytes, rel)
            }
            reportImport("Detecting runtime", stats[0], entries.size.toLong(),
                stats[1], totalBytes)
            importResult(dest, name, stats)
        }
    }

    private fun scanTree(c: Context, treeUri: Uri, docId: String, prefix: String,
                         entries: MutableList<Triple<String, String, Long>>, depth: Int) {
        check(depth <= 24) { "Folder is nested too deeply" }
        checkImportCancelled()
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
        val cols = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE)
        c.contentResolver.query(childrenUri, cols, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val childId = cursor.getString(0); val childName = cursor.getString(1) ?: continue
                val mime = cursor.getString(2) ?: ""
                if (childName in listOf(".git", "node_modules", "__pycache__")) continue
                val rel = if (prefix.isEmpty()) childName else "$prefix/$childName"
                if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                    scanTree(c, treeUri, childId, rel, entries, depth + 1)
                } else {
                    val size = if (cursor.isNull(3)) 0L else cursor.getLong(3)
                    entries.add(Triple(childId, rel, size))
                    if (entries.size % 50 == 0) reportImport("Scanning folder",
                        entries.size.toLong(), 0, entries.sumOf { it.third }, 0, rel)
                }
            }
        } ?: error("Could not read the selected folder")
    }

    private fun queryDocName(c: Context, treeUri: Uri, docId: String): String? {
        val uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
        c.contentResolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) return it.getString(0)
        }
        return null
    }

    fun importZip(c: Context, uri: Uri, args: Map<String, Any?>): Map<String, Any?> {
        val suggested = displayName(c, uri)
        val (dest, name) = subDir(c, args, suggested)
        return importGuard(args, dest) {
            val totalBytes = uriSize(c, uri)
            reportImport("Extracting ZIP", 0, 0, 0, totalBytes, suggested)
            val stats = longArrayOf(0, 0)
            var manifest: Map<String, String> = emptyMap()
            c.contentResolver.openInputStream(uri)?.use { raw ->
                val counting = object : java.io.FilterInputStream(BufferedInputStream(raw)) {
                    var read = 0L
                    override fun read(): Int { val r = super.read(); if (r >= 0) read++; return r }
                    override fun read(b: ByteArray, off: Int, len: Int): Int {
                        val n = super.read(b, off, len); if (n > 0) read += n; return n
                    }
                }
                ZipInputStream(counting).use { zip ->
                    var entry = zip.nextEntry
                    while (entry != null) {
                        checkImportCancelled()
                        val clean = entry.name.replace('\\', '/').trimStart('/')
                        if (clean == ".railhost-volume-manifest.json") {
                            val text = zip.readBytes().toString(Charsets.UTF_8)
                            manifest = Regex("\"path\"\\s*:\\s*\"([^\"]+)\"[^}]*\"sha256\"\\s*:\\s*\"([0-9a-f]+)\"")
                                .findAll(text)
                                .associate { it.groupValues[1] to it.groupValues[2] }
                        } else if (clean.isNotBlank() && !clean.split('/').any { it in listOf(".git", "node_modules", "__pycache__") }) {
                            val target = safeChild(dest, clean)
                            if (entry.isDirectory) target.mkdirs() else {
                                target.parentFile?.mkdirs()
                                FileOutputStream(target).use { out ->
                                    stats[1] += copyWithProgress(zip, out) {
                                        reportImport("Extracting ZIP", stats[0], 0,
                                            counting.read, totalBytes, clean) }
                                }
                                stats[0]++
                                check(stats[0] <= 20000 && stats[1] <= 1_000_000_000L) { "ZIP is too large to import (limit 1 GB / 20000 files)" }
                                reportImport("Extracting ZIP", stats[0], 0,
                                    counting.read, totalBytes, clean)
                            }
                        }
                        zip.closeEntry(); entry = zip.nextEntry
                    }
                }
            } ?: error("Could not read the selected ZIP")
            if (manifest.isNotEmpty()) {
                for ((rel, expected) in manifest) {
                    val f = safeChild(dest, rel)
                    check(f.exists()) { "Backup is missing $rel" }
                    val digest = MessageDigest.getInstance("SHA-256")
                    f.inputStream().use { input ->
                        val buf = ByteArray(65536)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            digest.update(buf, 0, n)
                        }
                    }
                    val actual = digest.digest()
                        .joinToString("") { "%02x".format(it) }
                    check(actual == expected) {
                        "Backup checksum mismatch for $rel; restore aborted" }
                }
            }
            reportImport("Detecting runtime", stats[0], stats[0], totalBytes, totalBytes)
            if (args["root"] != "data") unwrapSingleFolder(dest)
            importResult(dest, name, stats)
        }
    }

    fun importFiles(c: Context, uris: List<Uri>, args: Map<String, Any?>): Map<String, Any?>? {
        if (uris.isEmpty()) return null
        // A single ZIP picked through Files is extracted like a ZIP import.
        if (uris.size == 1 && displayName(c, uris[0]).lowercase().endsWith(".zip")) return importZip(c, uris[0], args)
        val (dest, name) = subDir(c, args, displayName(c, uris[0]))
        return importGuard(args, dest) {
            val totalBytes = uris.sumOf { uriSize(c, it) }
            reportImport("Copying files", 0, uris.size.toLong(), 0, totalBytes)
            val stats = longArrayOf(0, 0)
            for (uri in uris) {
                checkImportCancelled()
                val fileName = displayName(c, uri)
                val target = safeChild(dest, fileName)
                target.parentFile?.mkdirs()
                val base = stats[1]
                c.contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(target).use { out ->
                        stats[1] += copyWithProgress(input, out) { n ->
                            reportImport("Copying files", stats[0], uris.size.toLong(),
                                base + n, totalBytes, fileName) }
                    }
                } ?: error("Could not read $fileName")
                stats[0]++
                reportImport("Copying files", stats[0], uris.size.toLong(),
                    stats[1], totalBytes, fileName)
            }
            reportImport("Detecting runtime", stats[0], uris.size.toLong(),
                stats[1], totalBytes)
            importResult(dest, name, stats)
        }
    }

    private fun unwrapSingleFolder(dest: File) {
        val kids = dest.listFiles()?.filter { !it.name.startsWith(".") } ?: return
        if (kids.size == 1 && kids[0].isDirectory) {
            val inner = kids[0]
            inner.listFiles()?.forEach { it.renameTo(File(dest, it.name)) }
            inner.delete()
        }
    }

    private fun importResult(dest: File, name: String, stats: LongArray): Map<String, Any?> {
        // Detection runs on the service root even when uploading into a subfolder.
        var root = dest
        while (root.parentFile?.name != "apps" && root.parentFile != null) root = root.parentFile!!
        val d = detect(root)
        return mapOf("name" to name, "kind" to d.first, "command" to d.second, "port" to d.third,
            "files" to stats[0].toInt(), "bytes" to stats[1], "path" to "/root/apps/$name")
    }

    fun detect(dir: File): Triple<String, String, Int> {
        fun has(n: String) = File(dir, n).exists()
        val names = dir.list()?.toList() ?: emptyList()
        // PHP before Node: Laravel (and PHP+Vite generally) ships both
        // composer.json and package.json; the JS side is only the asset
        // build, prepared by prepareProject, not the server.
        if (has("artisan") && has("composer.json"))
            return Triple("PHP", "php artisan serve --host=0.0.0.0 --port=\$PORT", 8080)
        if (has("composer.json") || has("index.php") || names.any { it.lowercase().endsWith(".php") }) {
            val docroot = if (!has("index.php") && File(dir, "public/index.php").exists()) " -t public" else ""
            return Triple("PHP", "php -S 0.0.0.0:\$PORT$docroot", 8080)
        }
        if (has("package.json")) {
            val json = runCatching { JSONObject(File(dir, "package.json").readText()) }.getOrNull()
            val start = json?.optJSONObject("scripts")?.optString("start")?.takeIf { it.isNotBlank() }
            val main = json?.optString("main")?.takeIf { it.isNotBlank() } ?: "server.js"
            val pm = when {
                has("pnpm-lock.yaml") -> "pnpm"
                has("yarn.lock") -> "yarn"
                else -> json?.optString("packageManager")?.substringBefore("@")
                    ?.takeIf { it in listOf("npm", "yarn", "pnpm") } ?: "npm"
            }
            val cmd = when {
                start != null && start.startsWith("node ") -> start
                start != null -> "PORT=\$PORT $pm start"
                has(main) -> "node $main"
                has("index.js") -> "node index.js"
                else -> "PORT=\$PORT $pm start"
            }
            return Triple("Node.js", cmd, 3000)
        }
        if (has("go.mod") || names.any { it.lowercase().endsWith(".go") })
            return Triple("Go", "go run .", 8080)
        if (has("manage.py")) return Triple("Python", "python3 manage.py runserver 0.0.0.0:\$PORT", 8000)
        if (has("requirements.txt") || has("pyproject.toml") || names.any { it.lowercase().endsWith(".py") }) {
            val entry = listOf("app.py", "main.py", "server.py", "wsgi.py").firstOrNull { has(it) }
                ?: names.firstOrNull { it.lowercase().endsWith(".py") } ?: "app.py"
            return Triple("Python", "python3 $entry", 8000)
        }
        return Triple("Static", "python3 -m http.server \$PORT --bind 0.0.0.0", 8080)
    }

    fun listFiles(c: Context, service: String, path: String): List<Map<String, Any?>> {
        val base = appDir(c, service); base.mkdirs()
        val dir = if (path.isBlank()) base else safeChild(base, path)
        if (!dir.exists()) return emptyList()
        return (dir.listFiles()?.toList() ?: emptyList())
            .sortedWith(compareByDescending<File> { it.isDirectory }.thenBy { it.name.lowercase() })
            .map { f -> mapOf<String, Any?>("name" to f.name, "dir" to f.isDirectory,
                "size" to if (f.isDirectory) 0L else f.length(), "modified" to f.lastModified()) }
    }


    // Run one SQL statement against a database service inside Ubuntu.
    // SQL arrives base64-encoded and credentials travel in the process
    // environment, so neither is ever interpolated into the shell string.
    // Identifiers are re-validated here even though Dart already checks.
    fun dbQuery(c: Context, engine: String, name: String, port: Int,
                dbName: String, user: String, password: String,
                sqlB64: String, header: Boolean): Map<String, Any?> {
        val safeName = sanitizeName(name)
        val safeDb = dbName.replace(Regex("[^A-Za-z0-9_]"), "_")
        val safeUser = user.replace(Regex("[^A-Za-z0-9_]"), "_")
        val headerFlag = if (header) "" else "--skip-column-names"
        val sqliteHeader = if (header) "-header" else "-noheader"
        val cmd = when (engine) {
            "mariadb" -> "CLIENT=\$(command -v mariadb || command -v mysql); " +
                "printf %s \"\$DB_SQL_B64\" | base64 -d > /tmp/railhost-db.sql; " +
                "\"\$CLIENT\" --protocol=TCP -h127.0.0.1 -P$port -u$safeUser $safeDb " +
                "--batch --raw $headerFlag < /tmp/railhost-db.sql; rc=\$?; rm -f /tmp/railhost-db.sql; exit \$rc"
            "postgresql" -> "printf %s \"\$DB_SQL_B64\" | base64 -d > /tmp/railhost-db.sql; " +
                "psql -X -v ON_ERROR_STOP=1 -h 127.0.0.1 -p $port -U $safeUser -d $safeDb " +
                "-A -F \"\$(printf '\\t')\" ${if (header) "" else "-t"} -f /tmp/railhost-db.sql; " +
                "rc=\$?; rm -f /tmp/railhost-db.sql; exit \$rc"
            "redis" -> "printf %s \"\$DB_SQL_B64\" | base64 -d | redis-cli -h 127.0.0.1 -p $port --raw"
            else -> "mkdir -p /root/data/$safeName; " +
                "printf %s \"\$DB_SQL_B64\" | base64 -d > /tmp/railhost-db.sql; " +
                "sqlite3 -batch $sqliteHeader -separator \"\$(printf '\\t')\" " +
                "/root/data/$safeName/$safeDb.db < /tmp/railhost-db.sql; " +
                "rc=\$?; rm -f /tmp/railhost-db.sql; exit \$rc"
        }
        val env = mapOf("DB_SQL_B64" to sqlB64, "MYSQL_PWD" to password,
            "PGPASSWORD" to password, "REDISCLI_AUTH" to password)
        return runCatching {
            val proc = shell(c, cmd, env)
            val out = StringBuilder()
            val reader = Thread {
                runCatching { proc.inputStream.bufferedReader().forEachLine {
                    synchronized(out) { if (out.length < 200_000) out.append(it).append('\n') }
                } }
            }
            reader.start()
            val done = proc.waitFor(30, java.util.concurrent.TimeUnit.SECONDS)
            if (!done) {
                killTree(pidOf(proc))
                mapOf("ok" to false, "output" to "Query timed out after 30 seconds.\n$out")
            } else {
                reader.join(2000)
                mapOf("ok" to (proc.exitValue() == 0), "output" to out.toString())
            }
        }.getOrElse { mapOf("ok" to false, "output" to "Query failed: ${it.message}") }
    }

    fun packageStatus(c: Context, binary: String, versionCmd: String): Map<String, Any?> {
        if (!installed(c)) return mapOf("installed" to false, "version" to "")
        val check = shell(c, "command -v $binary >/dev/null 2>&1")
        check.inputStream.bufferedReader().readText()
        if (check.waitFor() != 0) return mapOf("installed" to false, "version" to "")
        val v = shell(c, versionCmd)
        val out = v.inputStream.bufferedReader().readText().trim().lines().firstOrNull() ?: ""
        v.waitFor()
        return mapOf("installed" to true, "version" to out.take(80))
    }

    fun readFile(c: Context, service: String, path: String): String? {
        val f = safeChild(appDir(c, service), path)
        if (!f.exists() || !f.isFile) return null
        check(f.length() <= 512 * 1024) { "File is larger than 512 KB; download it instead" }
        val bytes = f.readBytes()
        check(!bytes.contains(0.toByte())) { "Binary file cannot be edited here" }
        return String(bytes, Charsets.UTF_8)
    }

    fun writeFile(c: Context, service: String, path: String, content: String): Boolean {
        val f = safeChild(appDir(c, service), path)
        f.parentFile?.mkdirs()
        f.writeText(content, Charsets.UTF_8)
        f.setReadable(true, false); f.setWritable(true, false)
        return true
    }

    fun deleteFile(c: Context, service: String, path: String): Boolean {
        val base = appDir(c, service)
        if (path.isBlank()) return false
        val f = safeChild(base, path)
        return if (f.isDirectory) f.deleteRecursively() else f.delete()
    }

    fun makeDir(c: Context, service: String, path: String): Boolean {
        if (path.isBlank()) return false
        return safeChild(appDir(c, service), path).mkdirs()
    }

    // Rename .env files aside so dotenv-style loaders cannot inject values
    // that are not in RailHost Variables. Originals are kept, never deleted:
    // .env -> .env.railhost-ignored (timestamped if that already exists).
    fun hideEnvFiles(c: Context, service: String): List<String> {
        val base = appDir(c, service); val renamed = mutableListOf<String>()
        for (name in listOf(".env", ".env.local", ".env.production")) {
            val f = File(base, name)
            if (!f.exists() || !f.isFile) continue
            var dest = File(base, "$name.railhost-ignored")
            if (dest.exists()) dest = File(base, "$name.railhost-ignored-${System.currentTimeMillis()}")
            if (f.renameTo(dest)) renamed += "$name -> ${dest.name}"
        }
        return renamed
    }

    // ---- Volumes ----
    // Every service owns one persistent volume: /root/data/<service>.
    // Project code lives in /root/apps/<service>; the volume holds what
    // must survive redeploys (database files, uploads, app data) and is
    // exposed to the process as RAILHOST_VOLUME_PATH.
    fun volumeDir(c: Context, service: String): File {
        val base = File(rootfs(c), "root/data")
        val dir = File(base, sanitizeName(service))
        check(dir.canonicalPath.startsWith(base.canonicalPath)) {
            "Invalid service name" }
        return dir
    }
    fun volumeInfo(c: Context, names: List<String>): Map<String, Any?> {
        val out = mutableMapOf<String, Any?>()
        for (name in names) {
            val dir = volumeDir(c, name)
            var bytes = 0L; var files = 0; var modified = 0L
            if (dir.exists()) {
                dir.walkTopDown().forEach { f ->
                    if (f.isFile && !java.nio.file.Files.isSymbolicLink(f.toPath())) {
                        bytes += f.length(); files++
                        if (f.lastModified() > modified) modified = f.lastModified()
                    }
                }
            }
            out[name] = mapOf(
                "exists" to dir.exists(),
                "bytes" to bytes,
                "files" to files,
                "modified" to modified,
                "path" to "/root/data/${sanitizeName(name)}")
        }
        return out
    }
    // Empty a volume but keep the directory, so the service can start
    // again with a fresh volume. Caller stops the service first.
    fun clearVolume(c: Context, service: String): Map<String, Any?> {
        val dir = volumeDir(c, service)
        var removed = 0
        var failed = 0
        dir.listFiles()?.forEach { child ->
            if (deleteTree(child)) removed++ else failed++
        }
        dir.mkdirs()
        check(failed == 0) {
            "Volume partly emptied: $failed item(s) could not be deleted" }
        return mapOf("ok" to true, "removed" to removed,
            "path" to "/root/data/${sanitizeName(service)}")
    }

    fun writeDownload(c: Context, uri: Uri, args: Map<String, Any?>): Map<String, Any?> {
        val service = args["service"] as? String ?: error("No service")
        val path = args["path"] as? String ?: ""
        // root=data downloads the service volume (/root/data/<service>)
        // as a backup ZIP; default is the project folder (/root/apps).
        val base = if (args["root"] == "data") {
            val dataBase = File(rootfs(c), "root/data")
            val dir = File(dataBase, sanitizeName(service))
            check(dir.canonicalPath.startsWith(dataBase.canonicalPath)) {
                "Invalid service name" }
            dir
        } else appDir(c, service)
        val src = if (path.isBlank()) base else safeChild(base, path)
        check(src.exists()) { "File no longer exists" }
        c.contentResolver.openOutputStream(uri)?.use { out ->
            if (src.isDirectory) {
                ZipOutputStream(out).use { zip ->
                    val entries = mutableListOf<String>()
                    src.walkTopDown()
                        .filter { it.isFile &&
                            !java.nio.file.Files.isSymbolicLink(it.toPath()) }
                        .forEach { f ->
                            val rel = f.relativeTo(src).path
                            val digest = MessageDigest.getInstance("SHA-256")
                            zip.putNextEntry(ZipEntry(rel))
                            f.inputStream().use { input ->
                                val buf = ByteArray(65536)
                                while (true) {
                                    val n = input.read(buf)
                                    if (n < 0) break
                                    digest.update(buf, 0, n)
                                    zip.write(buf, 0, n)
                                }
                            }
                            zip.closeEntry()
                            val sha = digest.digest()
                                .joinToString("") { "%02x".format(it) }
                            entries += "{\"path\":\"$rel\"," +
                                "\"size\":${f.length()}," +
                                "\"sha256\":\"$sha\"}"
                        }
                    if (args["root"] == "data") {
                        zip.putNextEntry(
                            ZipEntry(".railhost-volume-manifest.json"))
                        val manifest = "{\"service\":\"${sanitizeName(service)}\"," +
                            "\"createdAt\":${System.currentTimeMillis()}," +
                            "\"files\":[${entries.joinToString(",")}]}"
                        zip.write(manifest.toByteArray(Charsets.UTF_8))
                        zip.closeEntry()
                    }
                }
            } else src.inputStream().use { it.copyTo(out) }
        } ?: error("Could not write the download")
        return mapOf("name" to src.name, "path" to path)
    }

    fun lanIp(): String = runCatching {
        NetworkInterface.getNetworkInterfaces().toList().flatMap { it.inetAddresses.toList() }
            .firstOrNull { it is Inet4Address && !it.isLoopbackAddress }?.hostAddress ?: "127.0.0.1"
    }.getOrDefault("127.0.0.1")
    fun memInfo(): Pair<Long, Long> = runCatching {
        val lines = File("/proc/meminfo").readLines()
        fun kb(k: String) = lines.first { it.startsWith(k) }.filter { it.isDigit() }.toLong() * 1024
        kb("MemTotal:") to kb("MemAvailable:")
    }.getOrDefault(0L to 0L)
    fun disk(ctx: Context): Pair<Long, Long> = runCatching {
        val st = StatFs(ctx.filesDir.absolutePath); st.totalBytes to st.availableBytes
    }.getOrDefault(0L to 0L)
    fun battery(ctx: Context): Int = runCatching {
        (ctx.getSystemService(Context.BATTERY_SERVICE) as BatteryManager)
            .getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
    }.getOrDefault(-1)
    fun netBytes(): Pair<Long, Long> {
        // TrafficStats is the Android-supported source; /proc/net/dev is
        // blocked for apps on modern Android, which left network at zero.
        val rx = TrafficStats.getTotalRxBytes()
        val tx = TrafficStats.getTotalTxBytes()
        if (rx >= 0 && tx >= 0) return rx to tx
        return runCatching {
            var r = 0L; var t = 0L
            File("/proc/net/dev").readLines().drop(2).forEach { line ->
                val p = line.trim().split(Regex("\\s+"))
                if (p.size > 9 && !p[0].startsWith("lo")) { r += p[1].toLong(); t += p[9].toLong() }
            }; r to t
        }.getOrDefault(0L to 0L)
    }
    // CPU %: /proc/stat is blocked for apps on modern Android (the chart
    // stayed empty), so fall back to summing utime+stime of this app's own
    // processes (RailHost + PRoot services share the app UID and are
    // readable). cpuSource tells the UI which one is being shown.
    var cpuSource: String = "app"
    private var lastCpuBusy = -1L
    private var lastCpuTotal = -1L
    private var lastCpuAt = 0L
    private var lastCpuPercent = 0.0
    @Synchronized
    fun cpuPercent(): Double {
        val now = SystemClock.elapsedRealtime()
        val stat = runCatching {
            val parts = File("/proc/stat").readLines()
                .first { it.startsWith("cpu ") }
                .split(Regex("\\s+")).drop(1).map { it.toLong() }
            val total = parts.sum()
            val idle = parts[3] + parts.getOrElse(4) { 0L }
            (total - idle) to total
        }.getOrNull()
        if (stat != null && stat.second > 0) {
            cpuSource = "phone"
            if (lastCpuTotal >= 0 && stat.second > lastCpuTotal) {
                lastCpuPercent = (100.0 * (stat.first - lastCpuBusy) /
                    (stat.second - lastCpuTotal)).coerceIn(0.0, 100.0)
            }
            lastCpuBusy = stat.first; lastCpuTotal = stat.second; lastCpuAt = now
            return lastCpuPercent
        }
        cpuSource = "app"
        val ticks = runCatching {
            var sum = 0L
            File("/proc").listFiles()?.forEach { dir ->
                if (!dir.name.all { it.isDigit() }) return@forEach
                runCatching {
                    val raw = File(dir, "stat").readText()
                    val rest = raw.substringAfterLast(") ").split(" ")
                    // rest[11]=utime, rest[12]=stime (fields 14,15 overall)
                    sum += rest[11].toLong() + rest[12].toLong()
                }
            }
            sum
        }.getOrDefault(-1L)
        if (ticks < 0) return lastCpuPercent
        if (lastCpuTotal >= 0 && now > lastCpuAt && ticks >= lastCpuTotal) {
            val cores = Runtime.getRuntime().availableProcessors().coerceAtLeast(1)
            // 100 ticks = 1 second of one core.
            val capacity = (now - lastCpuAt) / 10.0 * cores
            if (capacity > 0) {
                lastCpuPercent = (100.0 * (ticks - lastCpuTotal) / capacity)
                    .coerceIn(0.0, 100.0)
            }
        }
        lastCpuTotal = ticks; lastCpuAt = now
        return lastCpuPercent
    }
}

// Foreground service that keeps RailHost hosting in the background
// and brings it back after the APK process is killed/crashes
// (START_STICKY) or the phone reboots (BootReceiver). It runs a
// headless Flutter engine executing the Dart railhostBackground
// entrypoint, which restores only desired-running services and
// supervises them. Honest limit: some OEM battery managers
// (Xiaomi/HyperOS, Samsung, Oppo...) can still kill or block this
// service unless the user exempts RailHost from battery
// optimization and allows autostart; Android gives no guarantee.
class HostService : Service() {
    companion object {
        @Volatile private var backgroundEngine: FlutterEngine? = null
        fun start(ctx: Context) {
            val i = Intent(ctx, HostService::class.java)
            runCatching {
                if (Build.VERSION.SDK_INT >= 26) ctx.startForegroundService(i)
                else ctx.startService(i)
            }
        }
    }
    private var wakeLock: PowerManager.WakeLock? = null
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) nm.createNotificationChannel(
            NotificationChannel("host", "RailHost server",
                NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, "host")
            .setContentTitle("RailHost is running")
            .setContentText("Hosting on this phone. Services you left " +
                "running restart automatically after boot or a kill.")
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
        startForeground(1, n)
        if (wakeLock?.isHeld != true) {
            wakeLock = getSystemService(PowerManager::class.java)
                ?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "railhost:host")
                ?.apply { setReferenceCounted(false); acquire() }
        }
        ensureBackgroundEngine()
        return START_STICKY
    }
    private fun ensureBackgroundEngine() {
        if (backgroundEngine != null) return
        val loader = FlutterInjector.instance().flutterLoader()
        if (!loader.initialized()) {
            loader.startInitialization(applicationContext)
        }
        loader.ensureInitializationComplete(applicationContext, null)
        val engine = FlutterEngine(applicationContext)
        EngineChannel.register(applicationContext,
            engine.dartExecutor.binaryMessenger, null)
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(
                loader.findAppBundlePath(), "railhostBackground"))
        backgroundEngine = engine
    }
    override fun onDestroy() {
        runCatching { wakeLock?.release() }
        wakeLock = null
        super.onDestroy()
    }
}
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            "android.intent.action.QUICKBOOT_POWERON" ->
                HostService.start(context)
        }
    }
}


// Real PTY terminal using Termux terminal-emulator/terminal-view
// (Apache-2.0, see docs/THIRD-PARTY.md). The session process is PRoot
// running an interactive Ubuntu shell, so output streams live and
// full-screen programs (vim, htop, apt progress) render correctly.
class RailHostTerminalFactory(private val activity: MainActivity) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    companion object {
        val sessions = mutableMapOf<String, TerminalSession>()
        val views = mutableMapOf<String, RailHostTerminalView>()
        val ctrl = mutableMapOf<String, Boolean>() // sticky, one-shot like Termux
        val alt = mutableMapOf<String, Boolean>()
        var channel: MethodChannel? = null
        fun idForView(v: View): String? =
            views.entries.firstOrNull { it.value.view === v }?.key
        fun applyFontSize(size: Int) {
            for (tv in views.values) tv.applyFontSize(size)
        }
        fun closeSession(id: String) {
            val session = sessions.remove(id)
            views.remove(id); ctrl.remove(id); alt.remove(id)
            if (session != null) {
                try { session.javaClass.getMethod("finishIfRunning").invoke(session) }
                catch (_: Exception) {
                    try { session.javaClass.getMethod("kill").invoke(session) }
                    catch (_: Exception) {}
                }
            }
        }
        fun notifyModifier(id: String) {
            channel?.invokeMethod("modifier",
                mapOf("id" to id, "ctrl" to (ctrl[id] ?: false), "alt" to (alt[id] ?: false)))
        }
    }
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *> ?: emptyMap<Any, Any>()
        val id = params["id"] as? String ?: "terminal"
        val startDir = params["startDir"] as? String ?: "/root"
        return RailHostTerminalView(activity, id, startDir)
    }
}

class RailHostTerminalView(
    private val activity: MainActivity, private val id: String, startDir: String
) : PlatformView, TerminalViewClient, TerminalSessionClient {
    val view = TerminalView(activity, null)
    private val session: TerminalSession
    init {
        Engine.prepareRootfs(activity)
        val proot = File(Engine.nativeDir(activity), "libproot.so").absolutePath
        val root = Engine.rootfs(activity).absolutePath
        val shell = when {
            File(root, "usr/bin/fish").exists() -> "/usr/bin/fish"
            File(root, "bin/bash").exists() -> "/bin/bash"
            else -> "/bin/sh"
        }
        val argv = arrayOf(proot, "--link2symlink", "--kill-on-exit",
            "-r", root, "-0", "-b", "/dev", "-b", "/proc", "-b", "/sys",
            "-b", "${File(activity.filesDir, "tmp").absolutePath}:/tmp",
            "-w", startDir, shell, "-l")
        val env = arrayOf(
            "PROOT_LOADER=${File(Engine.nativeDir(activity), "libproot-loader.so").absolutePath}",
            "PROOT_TMP_DIR=${Engine.prootTmpDir(activity).absolutePath}",
            "HOME=/root", "USER=root", "LOGNAME=root", "HOSTNAME=railhost",
            "TERM=xterm-256color", "COLORTERM=truecolor", "TMPDIR=/tmp",
            "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "PS1=\\[\\e[1;32m\\]root@railhost\\[\\e[0m\\]:\\[\\e[1;34m\\]\\w\\[\\e[0m\\]# ")
        // Reuse the live session for this id so switching pages/tabs keeps
        // the shell, running command and scrollback instead of restarting.
        val existing = RailHostTerminalFactory.sessions[id]
        session = if (existing != null && existing.isRunning) {
            try {
                val f = TerminalSession::class.java.getDeclaredField("mClient")
                f.isAccessible = true; f.set(existing, this)
            } catch (_: Exception) {}
            existing
        } else {
            TerminalSession(proot, activity.filesDir.absolutePath, argv, env, 2000, this)
                .also { RailHostTerminalFactory.sessions[id] = it }
        }
        RailHostTerminalFactory.views[id] = this
        activity.registerForContextMenu(view) // enables selection More...
        view.setTerminalViewClient(this)
        view.setTextSize(activity.getSharedPreferences("railhost", Context.MODE_PRIVATE).getInt("terminalFontSize", 24))
        view.setBackgroundColor(0xFF08080E.toInt())
        view.attachSession(session)
        view.isFocusable = true; view.isFocusableInTouchMode = true
        view.post {
            view.requestFocus()
            val imm = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
            imm.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT)
        }
    }
    override fun getView(): View = view
    fun paste() { onPasteTextFromClipboard(session) }
    fun applyFontSize(size: Int) {
        fontSize = size.coerceIn(12, 48); view.setTextSize(fontSize)
    }
    fun toggleKeyboard() {
        view.requestFocus()
        val imm = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        imm.toggleSoftInput(InputMethodManager.SHOW_FORCED, 0)
    }
    override fun dispose() {
        // Keep the PTY session alive across navigation; it is reused by id
        // when the terminal/console is shown again.
    }
    // TerminalViewClient
    private var fontSize = activity.getSharedPreferences("railhost", Context.MODE_PRIVATE).getInt("terminalFontSize", 24)
    override fun onScale(scale: Float): Float {
        // Termux accumulates the pinch factor and expects it back until
        // it crosses the threshold; returning 1f every event reset the
        // accumulation, so pinch zoom never triggered.
        if (scale < 0.9f || scale > 1.1f) {
            val next = (fontSize + if (scale > 1f) 2 else -2).coerceIn(12, 48)
            if (next != fontSize) {
                activity.getSharedPreferences("railhost", Context.MODE_PRIVATE).edit()
                    .putInt("terminalFontSize", next).apply()
                RailHostTerminalFactory.applyFontSize(next)
            }
            return 1f
        }
        return scale
    }
    override fun onSingleTapUp(e: MotionEvent?) {
        view.requestFocus()
        val imm = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        imm.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT)
    }
    override fun shouldBackButtonBeMappedToEscape() = false
    override fun shouldEnforceCharBasedInput() = true
    override fun shouldUseCtrlSpaceWorkaround() = false
    override fun isTerminalViewSelected() = true
    override fun copyModeChanged(copyMode: Boolean) {}
    override fun onKeyDown(keyCode: Int, e: KeyEvent?, session: TerminalSession?) = false
    override fun onKeyUp(keyCode: Int, e: KeyEvent?) = false
    override fun onLongPress(event: MotionEvent?) = false
    // Sticky CTRL/ALT: true for the next key only, then cleared and the
    // shortcut bar highlight is updated, same as Termux extra keys.
    override fun readControlKey(): Boolean {
        val v = RailHostTerminalFactory.ctrl[id] ?: false
        if (v) { RailHostTerminalFactory.ctrl[id] = false
            activity.runOnUiThread { RailHostTerminalFactory.notifyModifier(id) } }
        return v
    }
    override fun readAltKey(): Boolean {
        val v = RailHostTerminalFactory.alt[id] ?: false
        if (v) { RailHostTerminalFactory.alt[id] = false
            activity.runOnUiThread { RailHostTerminalFactory.notifyModifier(id) } }
        return v
    }
    override fun readShiftKey() = false
    override fun readFnKey() = false
    override fun onCodePoint(codePoint: Int, ctrlDown: Boolean, session: TerminalSession?) = false
    override fun onEmulatorSet() {}
    // TerminalSessionClient
    override fun onTextChanged(changedSession: TerminalSession?) { view.onScreenUpdated() }
    override fun onTitleChanged(changedSession: TerminalSession?) {}
    override fun onSessionFinished(finishedSession: TerminalSession?) {}
    override fun onCopyTextToClipboard(session: TerminalSession?, text: String?) {
        val cm = activity.getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
        cm.setPrimaryClip(android.content.ClipData.newPlainText("terminal", text ?: ""))
    }
    override fun onPasteTextFromClipboard(session: TerminalSession?) {
        val cm = activity.getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
        val text = cm.primaryClip?.getItemAt(0)?.coerceToText(activity)?.toString() ?: return
        val bytes = text.toByteArray(); session?.write(bytes, 0, bytes.size)
    }
    override fun onBell(session: TerminalSession?) {}
    override fun onColorsChanged(session: TerminalSession?) {}
    override fun onTerminalCursorStateChange(state: Boolean) {}
    override fun getTerminalCursorStyle() = 0
    // Shared logging callbacks
    override fun logError(tag: String?, message: String?) {}
    override fun logWarn(tag: String?, message: String?) {}
    override fun logInfo(tag: String?, message: String?) {}
    override fun logDebug(tag: String?, message: String?) {}
    override fun logVerbose(tag: String?, message: String?) {}
    override fun logStackTraceWithMessage(tag: String?, message: String?, e: Exception?) {}
    override fun logStackTrace(tag: String?, e: Exception?) {}
}
