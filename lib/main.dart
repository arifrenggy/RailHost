import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

// RailHost identity: a signal box on a phone. Warm black, signal amber,
// track-bed lines, square corners. Railway-like flow, not Railway's purple.
const bg = Color(0xFF100F0D);
const panel = Color(0xFF171613);
const card = Color(0xFF1D1B17);
const line = Color(0xFF37332A);
const signal = Color(0xFFE8A33D);
const signalDark = Color(0xFFC9821E);
const green = Color(0xFF8FBC5A);
const amber = Color(0xFFE07A3F);
const red = Color(0xFFE05D4F);
const muted = Color(0xFFABA396);
const blue = Color(0xFF7FC7B5); // links: signal teal, not stock sky blue

const engine = MethodChannel('railhost/engine');
const terminalStream = EventChannel('railhost/terminal');
const pageNames = ['Projects','Packages','Canvas','Volumes','Terminal','Observability','Usage','Settings'];
const pageIcons = [Icons.folder, Icons.grid_view, Icons.account_tree, Icons.storage, Icons.terminal, Icons.show_chart, Icons.bar_chart, Icons.settings];

String shellQuote(String s) => "'${s.replaceAll("'", "'\\''")}'";

class Svc {
  String id, name, kind, command, health, restart;
  // Database services carry their engine and credentials explicitly, like
  // Railway: Variables are auto-set from these, and the Database tab uses
  // them to browse tables. Empty for ordinary app services.
  String engine, dbName, dbUser, dbPassword;
  int port, memLimit;
  // Stable public (proxy) port shown in the LAN URL. Allocated once,
  // persisted, and only changed by Random port/Save in Networking;
  // restart/redeploy reuse it so the address never moves on its own.
  int proxyPort;
  bool ignoreEnv;
  // Networking: chosen tunnel provider, its public URL while running,
  // ngrok token. (The old .railhost.local domain was removed: the phone
  // browser could not resolve it, so it only confused.)
  String tunnelChoice, tunnelUrl, ngrokToken, envHash;
  // Custom domain via a Cloudflare named tunnel: the user's own
  // hostname (e.g. app.example.com) and the tunnel token.
  // The token is a secret: it lives only in app-private storage,
  // is masked in the UI, passed to cloudflared via the TUNNEL_TOKEN
  // environment variable (never the command line), and is stripped
  // from every log line before display.
  String customDomain, cfTunnelToken;
  bool customTunnelRunning;
  // Desired state for the restart policy: true after a deploy the
  // user asked for, false after a deliberate Stop. A crash while
  // desired is what On failure / Always restart; a deliberate stop
  // is never restarted behind the user's back.
  bool desiredRunning;
  String projectId;
  // Framework template id (laravel/express/...) whose scaffold is
  // created on first deploy; empty for imported/empty services.
  String template;
  // Restart budget persisted with the service: an app restart or
  // the background engine must not reset it into an endless loop.
  int restartAttempts, nextRestartAt, lastDeployAt;
  Map<String, String> vars;
  Map<String, String> appliedVars;
  Svc(this.id, this.name, this.kind, this.port, this.command,
      {this.health = '/', this.restart = 'On failure',
      this.memLimit = 0, this.ignoreEnv = false, this.engine = '', this.proxyPort = 0,
      this.dbName = '', this.dbUser = '', this.dbPassword = '',
      this.tunnelChoice = 'cloudflare',
      this.tunnelUrl = '', this.ngrokToken = '', this.envHash = '',
      this.customDomain = '', this.cfTunnelToken = '',
      this.customTunnelRunning = false,
      this.desiredRunning = false,
      this.projectId = '', this.template = '',
      this.restartAttempts = 0, this.nextRestartAt = 0, this.lastDeployAt = 0,
      Map<String, String>? vars, Map<String, String>? appliedVars})
      : vars = vars ?? {}, appliedVars = appliedVars ?? {};
  bool get isDatabase => kind == 'Database';
  String get dbEngine {
    if (engine.isNotEmpty) return engine;
    final hint = '$name $command'.toLowerCase();
    if (hint.contains('postgres') || port == 5432) return 'postgresql';
    if (hint.contains('redis') || port == 6379) return 'redis';
    if (hint.contains('sqlite') || port == 0) return 'sqlite';
    return 'mariadb';
  }
  String get engineLabel => switch (dbEngine) {
        'mariadb' => 'MariaDB', 'postgresql' => 'PostgreSQL',
        'sqlite' => 'SQLite', 'redis' => 'Redis', _ => 'Database',
      };
  String get displayKind => isDatabase ? engineLabel : kind;
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'kind': kind, 'port': port,
      'command': command, 'proxyPort': proxyPort, 'health': health, 'restart': restart,
      'mem': memLimit, 'ignoreEnv': ignoreEnv, 'vars': vars, 'appliedVars': appliedVars,
      'engine': engine, 'dbName': dbName, 'dbUser': dbUser, 'dbPassword': dbPassword,
      'tunnelChoice': tunnelChoice,
      'tunnelUrl': tunnelUrl, 'ngrokToken': ngrokToken, 'envHash': envHash,
      'customDomain': customDomain, 'cfTunnelToken': cfTunnelToken,
      'customTunnelRunning': customTunnelRunning,
      'desiredRunning': desiredRunning,
      'projectId': projectId, 'template': template,
      'restartAttempts': restartAttempts, 'nextRestartAt': nextRestartAt,
      'lastDeployAt': lastDeployAt};
  factory Svc.fromJson(Map<String, dynamic> j) => Svc(j['id'], j['name'], j['kind'] ?? 'Service',
      j['port'] ?? 8080, j['command'] ?? '', health: j['health'] ?? '/',
      restart: j['restart'] ?? 'On failure', memLimit: j['mem'] ?? 0,
      proxyPort: j['proxyPort'] ?? 0,
      // .env is no longer rejected: Variables and .env stay in sync.
      ignoreEnv: false,
      engine: j['engine'] ?? '', dbName: j['dbName'] ?? '',
      dbUser: j['dbUser'] ?? '', dbPassword: j['dbPassword'] ?? '',
      // Legacy 'domain'/'domainPrefix' (.railhost.local) are dropped.
      tunnelChoice: const {'cloudflare', 'localhost.run', 'ngrok'}
              .contains(j['tunnelChoice'])
          ? j['tunnelChoice']
          : 'cloudflare',
      // A removed/unknown provider cannot keep claiming its old URL.
      tunnelUrl: const {'cloudflare', 'localhost.run', 'ngrok'}
              .contains(j['tunnelChoice'])
          ? (j['tunnelUrl'] ?? '')
          : '', ngrokToken: j['ngrokToken'] ?? '',
      envHash: j['envHash'] ?? '',
      customDomain: normalizeCustomDomain(j['customDomain'] ?? ''),
      cfTunnelToken: j['cfTunnelToken'] ?? '',
      customTunnelRunning: j['customTunnelRunning'] ?? false,
      desiredRunning: j['desiredRunning'] ?? false,
      projectId: j['projectId'] ?? '', template: j['template'] ?? '',
      restartAttempts: j['restartAttempts'] ?? 0,
      nextRestartAt: j['nextRestartAt'] ?? 0,
      lastDeployAt: j['lastDeployAt'] ?? 0,
      vars: Map<String, String>.from(j['vars'] ?? {}),
      appliedVars: Map<String, String>.from(j['appliedVars'] ?? j['vars'] ?? {}));
}

String randomDbPassword() {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789';
  final r = Random.secure();
  return List.generate(20, (_) => chars[r.nextInt(chars.length)]).join();
}
String sqlSafeName(String raw) =>
    raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');

// Healthcheck path is a path, not a URL: empty means "/", a missing
// leading slash is added, spaces/control characters are dropped so
// the probe request line can never be corrupted by the setting.
String normalizeHealthPath(String raw) {
  var path = raw.trim().replaceAll(RegExp(r'[\s\x00-\x1f]'), '');
  if (path.isEmpty) return '/';
  if (!path.startsWith('/')) path = '/$path';
  return path;
}

// .env <-> Variables sync helpers. Comments are never variables:
// full-line comments (including commented-out KEY=value), blank lines
// and inline comments are skipped by parseEnv, and mergeEnv writes
// Variables back into the existing file structure so comments, blank
// lines and ordering survive every sync instead of the file being
// regenerated sorted and comment-free.
Map<String, String> parseEnv(String content, {bool skipEmpty = false}) {
  final out = <String, String>{};
  for (final raw in content.split('\n')) {
    var line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('export ')) line = line.substring(7).trim();
    final i = line.indexOf('=');
    if (i <= 0) continue;
    final key = line.substring(0, i).trim();
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(key)) continue;
    var value = line.substring(i + 1).trim();
    final quoted = RegExp(r'''^"((?:[^"\\]|\\.)*)"|^'([^']*)' ''').firstMatch(value) ??
        RegExp(r'''^"((?:[^"\\]|\\.)*)"$|^'([^']*)'$''').firstMatch(value);
    if (quoted != null) {
      value = (quoted.group(1) ?? quoted.group(2) ?? '')
          .replaceAll(r'\n', '\n').replaceAll(r'\"', '"');
    } else {
      // Unquoted inline comment: KEY=value # note. A # glued to the
      // value (KEY=abc#123) is part of the value, as in dotenv.
      final hash = value.indexOf(RegExp(r'\s#'));
      if (hash >= 0) value = value.substring(0, hash).trimRight();
    }
    // Example files carry empty placeholders (APP_KEY=, DB_PASSWORD=).
    // Importing them overwrote real generated values with empty ones.
    if (skipEmpty && value.isEmpty) continue;
    out[key] = value;
  }
  return out;
}
String formatEnvValue(String v) {
  final needsQuote = v.contains(RegExp(r"[\s#\x22]")) || v.contains("'") || v.isEmpty;
  return needsQuote
      ? '"${v.replaceAll('\\', '\\\\').replaceAll('"', r'\"').replaceAll('\n', r'\n')}"'
      : v;
}
String formatEnv(Map<String, String> vars) {
  final keys = vars.keys.toList()..sort();
  return keys.map((k) => '$k=${formatEnvValue(vars[k]!)}').join('\n') +
      (keys.isEmpty ? '' : '\n');
}
// Write [vars] into [existing] .env content, preserving comments,
// blank lines, ordering, export prefixes and inline comments.
// Variables deleted from [vars] lose their line (comments stay);
// new variables are appended. Duplicate keys collapse to the first.
String mergeEnv(String existing, Map<String, String> vars) {
  if (existing.trim().isEmpty) return formatEnv(vars);
  final seen = <String>{};
  final out = <String>[];
  final keyLine = RegExp(r'^(\s*(?:export\s+)?)([A-Za-z_][A-Za-z0-9_]*)(\s*=\s*)(.*)$');
  for (final raw in existing.split('\n')) {
    final m = keyLine.firstMatch(raw);
    if (m == null || raw.trimLeft().startsWith('#')) {
      out.add(raw);
      continue;
    }
    final key = m.group(2)!;
    if (!vars.containsKey(key) || !seen.add(key)) continue;
    var rest = m.group(4)!;
    var suffix = '';
    final quoted = RegExp(r'''^"((?:[^"\\]|\\.)*)"|^'([^']*)' ''').firstMatch(rest) ??
        RegExp(r'''^"((?:[^"\\]|\\.)*)"$|^'([^']*)'$''').firstMatch(rest);
    if (quoted != null) {
      suffix = rest.substring(quoted.end);
    } else {
      final hash = rest.indexOf(RegExp(r'\s#'));
      if (hash >= 0) suffix = rest.substring(hash);
    }
    out.add('${m.group(1)}$key${m.group(3)}${formatEnvValue(vars[key]!)}$suffix');
  }
  while (out.isNotEmpty && out.last.trim().isEmpty) {
    out.removeLast();
  }
  final added = vars.keys.where((k) => !seen.contains(k)).toList()..sort();
  if (added.isNotEmpty) {
    if (out.isNotEmpty) out.add('');
    out.addAll(added.map((k) => '$k=${formatEnvValue(vars[k]!)}'));
  }
  return out.join('\n') + '\n';
}
String envHashOf(String content) {
  var h = 5381;
  for (final c in content.codeUnits) { h = ((h << 5) + h + c) & 0x7fffffff; }
  return '$h';
}

// Custom domain hostname: accepts a pasted URL and keeps only the
// host, lowercased. Returns '' when it is not a valid public hostname
// (needs at least one dot, valid labels, a letter TLD, no IP/localhost).
String normalizeCustomDomain(String raw) {
  var host = raw.trim().toLowerCase();
  host = host.replaceFirst(RegExp(r'^[a-z][a-z0-9+.-]*://'), '');
  host = host.split('/').first.split('?').first.split('#').first;
  host = host.split('@').last.split(':').first;
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  if (host.length < 4 || host.length > 253 || !host.contains('.')) return '';
  if (RegExp(r'^[0-9.]+$').hasMatch(host)) return '';
  final labels = host.split('.');
  for (final label in labels) {
    if (label.isEmpty || label.length > 63 ||
        !RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?$').hasMatch(label)) {
      return '';
    }
  }
  if (!RegExp(r'^[a-z]{2,}$').hasMatch(labels.last)) return '';
  return host;
}

class Deployment {
  String id, svcId, status, trigger;
  int at;
  // Log lines captured for THIS deployment only. They are snapshotted
  // when the deployment finishes and persisted with it, so a later
  // successful deploy never overwrites an older failed deploy's log
  // (previously every card showed the service's one live buffer).
  List<String> logs;
  Deployment(this.id, this.svcId, this.at, this.status, this.trigger,
      {List<String>? logs}) : logs = logs ?? [];
  Map<String, dynamic> toJson() => {'id': id, 'svc': svcId, 'at': at,
      'status': status, 'trigger': trigger,
      'logs': logs.length <= 2000 ? logs : logs.sublist(logs.length - 2000)};
  factory Deployment.fromJson(Map<String, dynamic> j) =>
      Deployment(j['id'], j['svc'], j['at'] ?? 0, j['status'] ?? '',
          j['trigger'] ?? '',
          logs: List<String>.from(j['logs'] ?? []));
}

class Project {
  String id, name, desc;
  bool favorite;
  // Per-project, not global: Deploy all / Shared Variables /
  // Environment in Project Settings must only affect this project.
  String environment;
  Map<String, String> sharedVars;
  // Sort keys for the Projects page: Creation = createdAt ascending,
  // Recent = updatedAt descending, Alphabetical = name. Legacy
  // projects without timestamps keep their saved order via the
  // index-based fallback assigned on load.
  int createdAt, updatedAt;
  Project(this.id, this.name,
      {this.desc = '', this.favorite = false,
      this.environment = 'production',
      Map<String, String>? sharedVars,
      int? createdAt, int? updatedAt})
      : sharedVars = sharedVars ?? {},
        createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch,
        updatedAt = updatedAt ?? createdAt ??
            DateTime.now().millisecondsSinceEpoch;
  void touch() => updatedAt = DateTime.now().millisecondsSinceEpoch;
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'desc': desc,
      'favorite': favorite, 'createdAt': createdAt, 'updatedAt': updatedAt,
      'environment': environment, 'sharedVars': sharedVars};
  factory Project.fromJson(Map<String, dynamic> j) => Project(
      j['id'] ?? 'p1', j['name'] ?? 'my-project',
      desc: j['desc'] ?? '', favorite: j['favorite'] ?? false,
      environment: j['environment'] ?? 'production',
      sharedVars: Map<String, String>.from(j['sharedVars'] ?? {}),
      createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0);
}

class Store extends ChangeNotifier {
  // Multiple projects/groups: services belong to a project, one is
  // active (Canvas/Project Settings show it). Legacy single-project
  // state migrates into the first project on load.
  List<Project> projects = [Project('p1', 'my-project', favorite: true)];
  String activeProjectId = 'p1';
  Project get activeProject => projects.firstWhere(
      (p) => p.id == activeProjectId, orElse: () => projects.first);
  String get projectName => activeProject.name;
  set projectName(String v) { activeProject.name = v; activeProject.touch(); }
  String get projectDesc => activeProject.desc;
  set projectDesc(String v) => activeProject.desc = v;
  bool get favorite => activeProject.favorite;
  set favorite(bool v) => activeProject.favorite = v;
  List<Svc> get projectServices => servicesOf(activeProject);
  List<Svc> servicesOf(Project p) => services.where((s) =>
      s.projectId == p.id ||
      // Legacy/unassigned services belong to the first project.
      (p.id == projects.first.id &&
          !projects.any((x) => x.id == s.projectId))).toList();
  Project createProject(String rawName) {
    var name = rawName.trim();
    if (name.isEmpty) name = 'project-${projects.length + 1}';
    final project = Project(
        'p${DateTime.now().millisecondsSinceEpoch}', name);
    projects.add(project);
    activeProjectId = project.id;
    log('Created project $name');
    save();
    return project;
  }
  void selectProject(Project p) {
    activeProjectId = p.id;
    p.touch(); // Recent sort: last opened first
    save();
  }
  // Projects page ordering. Recent: most recently opened/changed
  // first. Creation: oldest first. Alphabetical: A-Z, case-insensitive.
  List<Project> sortedProjects(String sort, [String query = '']) {
    final list = projects
        .where((p) => p.name.toLowerCase().contains(query.toLowerCase()))
        .toList();
    switch (sort) {
      case 'Creation':
        list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      case 'Alphabetical':
        list.sort((a, b) =>
            a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      default: // Recent
        list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    }
    return list;
  }
  String projectsSort = 'Recent';
  bool projectsGrid = true;
  Future<void> deleteProject(Project p) async {
    for (final svc in servicesOf(p).toList()) {
      try { await deleteService(svc); } catch (_) {}
    }
    if (projects.length <= 1) {
      // Last project: reset to a fresh empty one, never zero projects.
      p.name = 'my-project'; p.desc = ''; p.favorite = true;
      activeProjectId = p.id;
    } else {
      projects.remove(p);
      if (activeProjectId == p.id) activeProjectId = projects.first.id;
    }
    log('Deleted project ${p.name}');
    await save();
  }
  String? moveService(Svc svc, Project target) {
    if (svc.projectId == target.id) return null;
    svc.projectId = target.id;
    target.touch();
    log('Moved ${svc.name} to project ${target.name}');
    save();
    return null;
  }
  String get environment => activeProject.environment;
  set environment(String v) => activeProject.environment = v;
  String lang = 'en';
  String tr(String en, String id) => lang == 'id' ? id : en;
  List<Svc> services = [];
  List<Deployment> deployments = [];
  Map<String, String> get sharedVars => activeProject.sharedVars;
  set sharedVars(Map<String, String> v) => activeProject.sharedVars = v;
  String environmentFor(Svc svc) =>
      projects.where((p) => p.id == svc.projectId).firstOrNull
          ?.environment ??
      'production';
  Map<String, String> sharedVarsFor(Svc svc) =>
      projects.where((p) => p.id == svc.projectId).firstOrNull
          ?.sharedVars ??
      {};
  List<String> activity = [];
  Map<String, bool> running = {};
  final Set<String> deploying = {};
  // Package install state lives in the Store, not in the Packages page,
  // so switching pages mid-install does not lose the progress. The page
  // only renders this state and polls the install log lines.
  final Map<String, String> pkgStatus = {};
  final Map<String, String> pkgVersions = {};
  final Map<String, String> pkgLogs = {};
  final Set<String> pkgBusy = {};
  final Set<String> pkgRemoving = {};
  String pkgMessage = '';
  // Import/upload progress lives in the Store, not in a page or dialog,
  // so switching pages mid-import keeps it visible. Kotlin reports
  // stage + files/bytes done and total over railhost/import_progress.
  bool importRunning = false;
  String importLabel = '';
  String importStage = '';
  String importCurrent = '';
  String importError = '';
  int importFilesDone = 0, importFilesTotal = 0;
  int importBytesDone = 0, importBytesTotal = 0;
  double get importPercent {
    if (importBytesTotal > 0) {
      return (importBytesDone / importBytesTotal).clamp(0.0, 1.0);
    }
    if (importFilesTotal > 0) {
      return (importFilesDone / importFilesTotal).clamp(0.0, 1.0);
    }
    return 0;
  }
  void startImport(String label) {
    importRunning = true; importLabel = label;
    importStage = tr('Opening picker…', 'Membuka pemilih file…');
    importCurrent = ''; importError = '';
    importFilesDone = 0; importFilesTotal = 0;
    importBytesDone = 0; importBytesTotal = 0;
    notifyListeners();
  }
  void updateImport(Map<dynamic, dynamic> m) {
    importStage = m['stage']?.toString() ?? importStage;
    importCurrent = m['current']?.toString() ?? '';
    importFilesDone = (m['filesDone'] as num?)?.toInt() ?? importFilesDone;
    importFilesTotal = (m['filesTotal'] as num?)?.toInt() ?? importFilesTotal;
    importBytesDone = (m['bytesDone'] as num?)?.toInt() ?? importBytesDone;
    importBytesTotal = (m['bytesTotal'] as num?)?.toInt() ?? importBytesTotal;
    notifyListeners();
  }
  void finishImport([String error = '']) {
    importRunning = false; importError = error;
    notifyListeners();
  }
  void dismissImport() { importError = ''; importLabel = ''; notifyListeners(); }
  Future<void> cancelImport() async {
    importStage = tr('Cancelling…', 'Membatalkan…');
    notifyListeners();
    try { await engine.invokeMethod('cancelImport'); } catch (_) {}
  }
  Map<String, dynamic> info = {};
  // Config schema: bump when an update changes saved state shape.
  // The Preparing-data screen shows only when a saved state older
  // than this is migrated; current/fresh installs skip it entirely.
  static const configVersion = 5;
  bool initializing = false;
  bool migrating = false;
  String migrationStep = '';
  double migrationProgress = 0;
  Future<void> _migrationStep(String step, double progress) async {
    migrationStep = step;
    migrationProgress = progress;
    notifyListeners();
    // Let the screen paint each real step; no artificial long wait.
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  // Folders in Ubuntu with no matching service (left by older deletes).
  List<Map<String, dynamic>> orphanFolders = [];
  // Revision of the saved state this engine last loaded or wrote.
  // The UI engine and the headless background engine each hold their
  // own Store; without this, the background engine's stale copy
  // could resurrect stopped/deleted services and overwrite edits.
  int stateRevision = 0;
  // Unknown top-level fields from a newer APK version, preserved
  // verbatim on save so a downgrade does not silently drop them.
  Map<String, dynamic> extraStateFields = {};
  void _applyState(Map<String, dynamic> j) {
    stateRevision = (j['stateRevision'] as num?)?.toInt() ?? 0;
    const known = {
      'configVersion', 'stateRevision', 'projects', 'activeProjectId',
      'projectName', 'projectDesc', 'favorite', 'projectsSort',
      'projectsGrid', 'environment', 'pkgVersions', 'lang', 'services',
      'deployments', 'shared', 'activity',
    };
    extraStateFields = {
      for (final e in j.entries)
        if (!known.contains(e.key)) e.key: e.value,
    };
    final savedProjects = (j['projects'] as List? ?? [])
        .map((e) => Project.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    if (savedProjects.isNotEmpty) {
      projects = savedProjects;
      activeProjectId = j['activeProjectId'] ?? projects.first.id;
      if (!projects.any((p) => p.id == activeProjectId)) {
        activeProjectId = projects.first.id;
      }
    } else {
      projects = [Project('p1', j['projectName'] ?? 'my-project',
          desc: j['projectDesc'] ?? '', favorite: j['favorite'] ?? true)];
      activeProjectId = 'p1';
    }
    // Legacy projects have no timestamps: keep saved order as
    // creation order, most recent = last in the saved list.
    for (var i = 0; i < projects.length; i++) {
      if (projects[i].createdAt == 0) projects[i].createdAt = i + 1;
      if (projects[i].updatedAt == 0) {
        projects[i].updatedAt = projects[i].createdAt;
      }
    }
    projectsSort = const {'Recent', 'Creation', 'Alphabetical'}
            .contains(j['projectsSort'])
        ? j['projectsSort']
        : 'Recent';
    projectsGrid = j['projectsGrid'] ?? true;
    // Legacy global environment/shared migrate to the active project.
    if (j['environment'] != null &&
        activeProject.environment == 'production') {
      activeProject.environment = j['environment'];
    }
    pkgVersions.clear(); pkgVersions.addAll(Map<String, String>.from(j['pkgVersions'] ?? {}));
    lang = j['lang'] ?? 'en';
    services = (j['services'] as List? ?? []).map((e) => Svc.fromJson(e)).toList();
    deployments = (j['deployments'] as List? ?? []).map((e) => Deployment.fromJson(e)).toList();
    if (activeProject.sharedVars.isEmpty && j['shared'] != null) {
      activeProject.sharedVars =
          Map<String, String>.from(j['shared'] ?? {});
    }
    activity = List<String>.from(j['activity'] ?? []);
    for (final svc in services) {
      if (!projects.any((p) => p.id == svc.projectId)) {
        svc.projectId = activeProject.id;
      }
      // Old configs have no desiredRunning: an Active deployment
      // means the user left it running, so the restart policy
      // owns it. A deliberate Stop marks deployments Removed.
      if (!svc.desiredRunning && deployments.any(
          (d) => d.svcId == svc.id && d.status == 'Active')) {
        svc.desiredRunning = true;
      }
      svc.health = normalizeHealthPath(svc.health);
      if (svc.memLimit < 0) svc.memLimit = 0;
    }
  }
  // Reload saved state when another engine wrote a newer revision.
  // SharedPreferences caches per engine, so reload() is required to
  // even see the other engine's write.
  Future<bool> reloadStateIfNewer() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final raw = p.getString('state');
      if (raw == null) return false;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final rev = (j['stateRevision'] as num?)?.toInt() ?? 0;
      if (rev <= stateRevision) return false;
      _applyState(j);
      for (final svc in services.where((x) => x.isDatabase)) {
        normalizeDatabase(svc);
      }
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }
  Future<void> load() async {
    initializing = true;
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.reload();
    var raw = p.getString('state');
    Map<String, dynamic>? parsed;
    if (raw != null) {
      try {
        parsed = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        // Corrupt state: keep the broken copy for inspection, fall
        // back to the pre-migration backup, else start fresh. The
        // app must never lock on a loading screen over bad JSON.
        await p.setString('state-corrupt', raw);
        raw = p.getString('state-backup');
        if (raw != null) {
          try {
            parsed = jsonDecode(raw) as Map<String, dynamic>;
          } catch (_) {
            parsed = null;
          }
        }
        activity.insert(0,
            '${DateTime.now().millisecondsSinceEpoch}|Saved state was '
            'corrupt; ${parsed != null ? 'restored the backup copy' : 'started fresh, broken copy kept'}');
      }
    }
    if (parsed != null) {
      final j = parsed;
      final savedVersion = (j['configVersion'] as num?)?.toInt() ?? 0;
      migrating = savedVersion < configVersion;
      if (migrating && raw != null) {
        await p.setString('state-backup', raw);
      }
      if (migrating) {
        await _migrationStep('Preparing data…', 0.1);
        await _migrationStep('Initializing projects…', 0.3);
      }
      _applyState(j);
      if (migrating) {
        await _migrationStep('Initializing services and ports…', 0.55);
      }
      for (final svc in services.where((x) => x.isDatabase)) {
        normalizeDatabase(svc);
      }
      var proxyChanged = false;
      for (final svc in services.where((x) => !x.isDatabase)) {
        final before = svc.proxyPort;
        ensureProxyPort(svc);
        if (svc.proxyPort != before) proxyChanged = true;
      }
      if (migrating) {
        await _migrationStep('Initializing databases and logs…', 0.8);
      }
      if (proxyChanged || migrating) await save();
    }
    await validateTunnelStatus();
    await refreshInfo();
    if (migrating && installed) {
      // Remove every stale .railhost.local entry the removed local
      // domain feature wrote into Ubuntu /etc/hosts.
      try {
        await engine.invokeMethod('exec', {'command':
            "grep -v 'railhost.local' /etc/hosts > /tmp/hosts.rh "
            "2>/dev/null; cat /tmp/hosts.rh > /etc/hosts"});
      } catch (_) {}
    }
    await scanOrphans();
    if (migrating) {
      await _migrationStep('Saving updated configuration…', 1);
      await save();
    }
    migrating = false;
    initializing = false;
    notifyListeners();
  }
  // Persisted tunnelUrl/customTunnelRunning can outlive the tunnel
  // process itself (reboot, APK kill). On load, keep the status only
  // when a tunnel process is actually running; otherwise clear it so
  // the UI never shows a dead public URL as open.
  Future<void> validateTunnelStatus() async {
    for (final svc in services) {
      if (svc.tunnelUrl.isNotEmpty) {
        var alive = false;
        for (final provider in tunnelChoices.keys) {
          try {
            alive = alive || await engine.invokeMethod('running', {
                  'id': 'tunnel-${svc.id}-$provider',
                  'name': 'tunnel-${svc.name}', 'port': 0}) == true;
          } catch (_) {}
        }
        if (!alive) svc.tunnelUrl = '';
      }
      if (svc.customTunnelRunning) {
        var alive = false;
        try {
          alive = await engine.invokeMethod('running', {
                'id': 'custom-${svc.id}',
                'name': 'custom-${svc.name}', 'port': 0}) == true;
        } catch (_) {}
        if (!alive) svc.customTunnelRunning = false;
      }
    }
  }
  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final rawSaved = p.getString('state');
    if (rawSaved != null) {
      try {
        final savedRev = (jsonDecode(rawSaved)['stateRevision'] as num?)
                ?.toInt() ??
            0;
        if (savedRev > stateRevision) {
          if (backgroundMode) {
            // The UI wrote newer state (user edit, stop, delete).
            // Never overwrite it with this engine's stale copy;
            // reload and let the next supervisor cycle re-derive.
            await reloadStateIfNewer();
            return;
          }
          stateRevision = savedRev;
        }
      } catch (_) {}
    }
    stateRevision++;
    await p.setString('state', jsonEncode({
      ...extraStateFields,
      'configVersion': configVersion,
      'stateRevision': stateRevision,
      'projectName': projectName, 'projectDesc': projectDesc,
      'projects': projects.map((p) => p.toJson()).toList(),
      'activeProjectId': activeProjectId,
      'projectsSort': projectsSort, 'projectsGrid': projectsGrid,
      'environment': environment, 'pkgVersions': pkgVersions,
      'favorite': favorite, 'lang': lang,
      'services': services.map((s) => s.toJson()).toList(),
      'deployments': deployments.take(50).map((d) => d.toJson()).toList(),
      'shared': sharedVars, 'activity': activity.take(200).toList(),
    }));
    notifyListeners();
  }
  // Every known secret value, for masking logs before they are
  // shown, copied, shared or persisted with a deployment.
  List<String> secretValues() {
    final out = <String>{};
    final keyLike = RegExp(r'(KEY|TOKEN|SECRET|PASSWORD|PASSWD|AUTH)',
        caseSensitive: false);
    for (final svc in services) {
      for (final v in [svc.dbPassword, svc.ngrokToken, svc.cfTunnelToken]) {
        if (v.length >= 4) out.add(v);
      }
      for (final e in {...svc.vars, ...sharedVarsFor(svc)}.entries) {
        if (keyLike.hasMatch(e.key) && e.value.length >= 4 &&
            !e.value.contains(r'${{')) {
          out.add(e.value);
        }
      }
    }
    return out.toList()..sort((a, b) => b.length.compareTo(a.length));
  }
  String maskSecrets(String line) {
    var out = line;
    for (final secret in secretValues()) {
      out = out.replaceAll(secret, '[secret hidden]');
      out = out.replaceAll(Uri.encodeComponent(secret), '[secret hidden]');
    }
    // URL credentials nobody registered as a variable.
    out = out.replaceAllMapped(
        RegExp(r'://([^:/@\s]+):([^@\s]+)@'),
        (m) => '://${m.group(1)}:[secret hidden]@');
    return out;
  }
  List<String> maskSecretLines(List<String> lines) =>
      lines.map(maskSecrets).toList();
  void log(String msg) {
    activity.insert(
        0, '${DateTime.now().millisecondsSinceEpoch}|${maskSecrets(msg)}');
    save();
  }
  Future<void> refreshInfo() async {
    if (backgroundMode) await reloadStateIfNewer();
    try {
      info = Map<String, dynamic>.from(await engine.invokeMethod('info'));
      for (final s in services) {
        running[s.id] = await engine.invokeMethod('running', {'id': s.id, 'name': s.name, 'port': s.port}) == true;
        if (running[s.id] == true && s.port > 0) {
          ensureProxyPort(s);
          await engine.invokeMethod('ensureProxy',
              {'id': s.id, 'port': s.port, 'proxyPort': s.proxyPort});
        }
        if (running[s.id] != true && !s.desiredRunning) {
          for (final d in deployments.where((d) => d.svcId == s.id && d.status == 'Active')) {
            d.status = 'Removed';
          }
        }
      }
    } catch (_) {}
    // Limits supervisor: memory, healthcheck and restart policy are
    // enforced here on the same 3-second refresh the UI already
    // runs, while the RailHost process (foreground service) lives.
    unawaited(superviseServices());
  }

  // ---- Limits supervisor (memory / healthcheck / restart policy) ----
  final Map<String, int> healthFailures = {};
  final Map<String, int> memoryStrikes = {};
  final Map<String, int> healthFailureSince = {};
  final Map<String, int> deployGeneration = {};
  final Map<String, int> healthySince = {};
  final Set<String> supervising = {};
  // True only in the headless background engine (HostService). The UI
  // engine supervises only while resumed, so the two engines never
  // redeploy the same service at the same time.
  bool backgroundMode = false;
  bool uiResumed = true;
  static const maxRestartAttempts = 5;
  static int restartBackoffSeconds(int attempt) =>
      attempt <= 1 ? 5 : attempt == 2 ? 10 : attempt == 3 ? 20
          : attempt == 4 ? 40 : 60;

  // Auto-restart after APK crash/kill or phone reboot: restore ONLY
  // services the user left desired-running. A deliberate Stop sets
  // desiredRunning=false and is never resurrected. Restart policy
  // still applies: Never means no automatic restore either.
  Future<List<String>> restoreDesiredServices() async {
    if (!installed) return [];
    final restored = <String>[];
    for (final svc in List.of(services)) {
      if (!svc.desiredRunning) continue;
      var alive = running[svc.id] == true;
      try {
        alive = await engine.invokeMethod('running',
            {'id': svc.id, 'name': svc.name, 'port': svc.port}) == true;
      } catch (_) {}
      running[svc.id] = alive;
      if (alive) continue;
      if (svc.restart == 'Never') {
        log('Auto-restart skipped for ${svc.name}: restart policy Never.');
        continue;
      }
      // Auto-restart counts against the same persisted budget as
      // restart policy, so repeated app restarts cannot loop a
      // failing service forever.
      if (svc.restartAttempts >= maxRestartAttempts) {
        svc.desiredRunning = false;
        log('${svc.name} gave up after $maxRestartAttempts restart '
            'attempts. Fix it, then Deploy manually.');
        continue;
      }
      if (svc.nextRestartAt > DateTime.now().millisecondsSinceEpoch) {
        continue;
      }
      svc.restartAttempts += 1;
      svc.nextRestartAt = DateTime.now().millisecondsSinceEpoch +
          restartBackoffSeconds(svc.restartAttempts) * 1000;
      await save();
      log('Auto-restarting ${svc.name} (was running before '
          'the app/phone stopped).');
      await deploy(svc, 'Auto-restart');
      if (running[svc.id] == true) restored.add(svc.name);
    }
    if (restored.isNotEmpty) {
      log('Auto-restart restored: ${restored.join(', ')}');
    }
    notifyListeners();
    await save();
    return restored;
  }

  Future<void> superviseServices({DateTime? now}) async {
    if (!installed) return;
    if (!backgroundMode && !uiResumed) return;
    for (final svc in List.of(services)) {
      if (!svc.desiredRunning || deploying.contains(svc.id) ||
          !supervising.add(svc.id)) {
        continue;
      }
      var claimed = false;
      try {
        // UI and background engines supervise from separate Stores;
        // the native claim makes only one of them act per service.
        try {
          claimed = await engine.invokeMethod('claimSupervise',
              {'id': svc.id}) != 0;
        } catch (_) { claimed = true; }
        if (claimed) await _supervise(svc, now ?? DateTime.now());
      } catch (_) {
      } finally {
        supervising.remove(svc.id);
        if (claimed) {
          try {
            await engine.invokeMethod('releaseSupervise', {'id': svc.id});
          } catch (_) {}
        }
      }
    }
  }

  Future<void> _failService(Svc svc, String reason, DateTime now) async {
    log('$reason Stopping ${svc.name}.');
    for (final d in deployments.where(
        (d) => d.svcId == svc.id && d.status == 'Active')) {
      d.status = 'Failed';
      d.logs = [...d.logs, reason];
    }
    try {
      await engine.invokeMethod('stop',
          {'id': svc.id, 'name': svc.name, 'port': svc.port});
    } catch (_) {}
    running[svc.id] = false;
    healthFailures.remove(svc.id);
    memoryStrikes.remove(svc.id);
    healthySince.remove(svc.id);
    final attempt = svc.restartAttempts + 1;
    svc.nextRestartAt = now.millisecondsSinceEpoch +
        restartBackoffSeconds(attempt) * 1000;
    notifyListeners();
    await save();
  }

  Future<void> _supervise(Svc svc, DateTime now) async {
    final nowMs = now.millisecondsSinceEpoch;
    if (running[svc.id] == true) {
      // Memory limit: RSS of the service process tree, two strikes
      // (about 6 seconds over) so a brief spike is not a kill.
      if (svc.memLimit > 0) {
        var rssMb = 0.0;
        try {
          final r = await engine.invokeMethod('serviceMemory',
              {'id': svc.id, 'name': svc.name});
          if (r is num) rssMb = r.toDouble();
        } catch (_) {}
        if (rssMb > svc.memLimit) {
          final strikes = (memoryStrikes[svc.id] ?? 0) + 1;
          memoryStrikes[svc.id] = strikes;
          if (strikes >= 2) {
            await _failService(svc,
                'Memory limit exceeded for ${svc.name}: RSS '
                '${rssMb.toStringAsFixed(0)} MB > ${svc.memLimit} MB.',
                now);
            return;
          }
        } else {
          memoryStrikes.remove(svc.id);
        }
      }
      // Healthcheck: custom path is strict (2xx/3xx), default "/"
      // only needs the app to answer. A slow phone under load can
      // miss probes, so require five failures spanning at least
      // 30 seconds before calling a running service unhealthy.
      if (svc.port > 0) {
        var answered = false;
        try {
          answered = await engine.invokeMethod('probe', {
                'port': svc.port,
                'path': normalizeHealthPath(svc.health),
                'tcpOnly': svc.isDatabase,
                'strict': normalizeHealthPath(svc.health) != '/',
              }) ==
              true;
        } catch (_) {}
        if (!answered) {
          // One immediate retry: a single dropped probe under load
          // is not a health failure at all.
          try {
            answered = await engine.invokeMethod('probe', {
                  'port': svc.port,
                  'path': normalizeHealthPath(svc.health),
                  'tcpOnly': svc.isDatabase,
                  'strict': normalizeHealthPath(svc.health) != '/',
                }) ==
                true;
          } catch (_) {}
        }
        if (!answered) {
          final failures = (healthFailures[svc.id] ?? 0) + 1;
          healthFailures[svc.id] = failures;
          healthFailureSince.putIfAbsent(svc.id, () => nowMs);
          healthySince.remove(svc.id);
          if (failures >= 5 &&
              nowMs - (healthFailureSince[svc.id] ?? nowMs) >= 30000) {
            await _failService(svc,
                'Healthcheck failed for ${svc.name}: '
                '${normalizeHealthPath(svc.health)} did not answer '
                'healthy for 30 seconds.',
                now);
          }
          return;
        }
      }
      healthFailures.remove(svc.id);
      healthFailureSince.remove(svc.id);
      final since = healthySince.putIfAbsent(svc.id, () => nowMs);
      // A minute healthy clears the restart budget.
      if (nowMs - since >= 60000 && svc.restartAttempts != 0) {
        svc.restartAttempts = 0; svc.nextRestartAt = 0; save();
      }
      return;
    }
    // Desired but marked not running. Verify before acting: the
    // running flag can be stale (other engine deployed it, probe
    // raced a restart), and redeploying a healthy service is the
    // loop this guard exists to prevent.
    var actuallyAlive = false;
    try {
      actuallyAlive = await engine.invokeMethod('running',
          {'id': svc.id, 'name': svc.name, 'port': svc.port}) == true;
      if (!actuallyAlive && svc.port > 0) {
        actuallyAlive = await engine.invokeMethod('probe', {
              'port': svc.port,
              'path': normalizeHealthPath(svc.health),
              'tcpOnly': svc.isDatabase,
              'strict': false,
            }) ==
            true;
      }
    } catch (_) {}
    if (actuallyAlive) {
      running[svc.id] = true;
      healthFailures.remove(svc.id);
      healthFailureSince.remove(svc.id);
      notifyListeners();
      return;
    }
    if (svc.nextRestartAt > nowMs) return;
    int? exitCode;
    try {
      final r = await engine.invokeMethod('exitCode', {'id': svc.id});
      if (r is num) exitCode = r.toInt();
    } catch (_) {}
    // No exit code means no tracked process died: app/phone restart
    // or a stale flag. Right after a deploy that is not proof of a
    // crash, so wait out a grace period instead of redeploying.
    if (exitCode == null &&
        svc.lastDeployAt > 0 &&
        nowMs - svc.lastDeployAt < 30000) {
      return;
    }
    final shouldRestart = switch (svc.restart) {
      'Always' => true,
      'On failure' => exitCode != 0,
      _ => false, // Never
    };
    if (!shouldRestart) {
      svc.desiredRunning = false;
      for (final d in deployments.where(
          (d) => d.svcId == svc.id && d.status == 'Active')) {
        d.status = 'Removed';
      }
      log('${svc.name} stopped (restart policy: ${svc.restart}'
          '${exitCode != null ? ', exit code $exitCode' : ''}).');
      notifyListeners();
      await save();
      return;
    }
    final attempt = svc.restartAttempts + 1;
    if (attempt > maxRestartAttempts) {
      svc.desiredRunning = false;
      log('${svc.name} gave up after $maxRestartAttempts restart '
          'attempts. Fix it, then Deploy manually.');
      notifyListeners();
      await save();
      return;
    }
    svc.restartAttempts = attempt;
    svc.nextRestartAt = nowMs + restartBackoffSeconds(attempt) * 1000;
    await save();
    log('Restarting ${svc.name} (attempt $attempt/$maxRestartAttempts, '
        'policy: ${svc.restart}).');
    await deploy(svc, 'Restart policy');
    if (running[svc.id] == true) {
      healthFailures.remove(svc.id);
      memoryStrikes.remove(svc.id);
      healthySince[svc.id] = DateTime.now().millisecondsSinceEpoch;
    }
  }
  bool get installed => info['installed'] == true;
  bool get baseReady => info['baseReady'] == true;
  String get lanIp => (info['lanIp'] ?? '127.0.0.1').toString();
  // New projects and databases get a random high port instead of the
  // usual 3000/8080/3306/5432, so two services (or another app already
  // using a well-known port) do not collide. Existing services keep
  // their port so their address does not change under the user.
  int randomFreePort({Svc? exclude}) {
    final used = services.where((x) => x != exclude)
        .expand((x) => [x.port, x.proxyPort]).toSet();
    final r = Random.secure();
    for (var i = 0; i < 200; i++) {
      final port = 10000 + r.nextInt(50000); // 10000-59999
      if (!used.contains(port)) return port;
    }
    var port = 10000;
    while (used.contains(port)) { port++; }
    return port;
  }
  // Allocate the stable proxy port once. Existing valid values are
  // never touched here; only Random port/Save may change them.
  int ensureProxyPort(Svc svc) {
    if (svc.isDatabase || svc.port <= 0) return svc.proxyPort;
    final clash = svc.proxyPort <= 0 || svc.proxyPort == svc.port ||
        services.any((x) => x != svc &&
            (x.port == svc.proxyPort || x.proxyPort == svc.proxyPort));
    if (clash) svc.proxyPort = randomFreePort(exclude: svc);
    return svc.proxyPort;
  }
  int proxyPort(Svc svc) => svc.proxyPort;
  // The address the user opens: stable public proxy port for web
  // services (46767), never the internal process port (58499).
  // Databases have no proxy, so their port is the public port.
  int publicPort(Svc svc) =>
      (svc.isDatabase || svc.proxyPort <= 0) ? svc.port : svc.proxyPort;
  List<num> proxyBytes(Svc svc) {
    final p = (info['proxy'] as Map?)?[svc.id];
    return p is List && p.length > 2 ? [(p[1] as num), (p[2] as num)] : [0, 0];
  }
  String serviceUrl(Svc svc) =>
      'http://$lanIp:${svc.proxyPort > 0 ? svc.proxyPort : svc.port}';
  // Fill engine/credentials for a database service and auto-set its
  // connection Variables the way Railway does. Existing user values are
  // kept on load; create/settings/deploy refresh the connection keys.
  void normalizeDatabase(Svc t, {bool refreshVars = false}) {
    if (!t.isDatabase) return;
    t.engine = t.dbEngine;
    if (t.dbName.isEmpty) t.dbName = sqlSafeName(t.name).isEmpty ? 'railhost' : sqlSafeName(t.name);
    // MariaDB app user is never root: root@localhost only works over the
    // socket, so TCP queries as root@127.0.0.1 were denied. Repair
    // existing services that were created with root.
    if (t.engine == 'mariadb' && (t.dbUser.isEmpty || t.dbUser == 'root')) {
      t.dbUser = 'railhost';
      refreshVars = true; // stale MYSQLUSER=root must not survive repair
    } else if (t.dbUser.isEmpty) {
      t.dbUser = switch (t.engine) { 'postgresql' => 'postgres', 'sqlite' => '', 'redis' => 'default', _ => 'railhost' };
    }
    if (t.dbPassword.isEmpty && t.engine != 'sqlite') t.dbPassword = randomDbPassword();
    // Redis used to run open on the LAN with no password in its URL.
    // Refresh its connection variables so existing services pick up
    // the mandatory password on next deploy instead of a stale URL.
    if (t.engine == 'redis' &&
        !(t.vars['REDIS_URL'] ?? '').contains(Uri.encodeComponent(t.dbPassword))) {
      refreshVars = true;
    }
    if (t.port == 0 && t.engine != 'sqlite') {
      t.port = randomFreePort(exclude: t);
    }
    for (final e in dbVars(t).entries) {
      if (refreshVars || !t.vars.containsKey(e.key)) t.vars[e.key] = e.value;
    }
    t.command = dbCommand(t);
  }
  String dbUrl(Svc t, {String host = '127.0.0.1'}) {
    final user = Uri.encodeComponent(t.dbUser);
    final pass = Uri.encodeComponent(t.dbPassword);
    final auth = t.dbPassword.isEmpty ? user : '$user:$pass';
    return switch (t.dbEngine) {
      'mariadb' => 'mysql://$auth@$host:${t.port}/${t.dbName}',
      'postgresql' => 'postgresql://$auth@$host:${t.port}/${t.dbName}',
      'redis' => 'redis://$auth@$host:${t.port}',
      _ => 'sqlite:///root/data/${t.name}/${t.dbName}.db',
    };
  }
  Map<String, String> dbVars(Svc t) => switch (t.dbEngine) {
        'mariadb' => {
            'DATABASE_URL': dbUrl(t),
            'MYSQL_URL': dbUrl(t),
            'MYSQLHOST': '127.0.0.1',
            'MYSQLPORT': '${t.port}',
            'MYSQLUSER': t.dbUser,
            'MYSQLPASSWORD': t.dbPassword,
            'MYSQL_ROOT_PASSWORD': t.dbPassword,
            'MYSQLDATABASE': t.dbName,
          },
        'postgresql' => {
            'DATABASE_URL': dbUrl(t),
            'DATABASE_PUBLIC_URL': dbUrl(t),
            'PGHOST': '127.0.0.1',
            'PGPORT': '${t.port}',
            'PGUSER': t.dbUser,
            'PGPASSWORD': t.dbPassword,
            'PGDATABASE': t.dbName,
            'POSTGRES_USER': t.dbUser,
            'POSTGRES_PASSWORD': t.dbPassword,
            'POSTGRES_DB': t.dbName,
          },
        'redis' => {
            'DATABASE_URL': dbUrl(t),
            'REDIS_URL': dbUrl(t),
            'REDISHOST': '127.0.0.1',
            'REDISPORT': '${t.port}',
            'REDISUSER': t.dbUser,
            'REDISPASSWORD': t.dbPassword,
          },
        _ => {
            'DATABASE_URL': dbUrl(t),
            'SQLITE_PATH': '/root/data/${t.name}/${t.dbName}.db',
          },
      };
  // Pakai database / Link: DATABASE_URL plus the DB_* variables that
  // Laravel/PHP actually read (Laravel ignores DATABASE_URL). Values
  // are references, so they follow the database port/password.
  void linkDatabase(Svc svc, Svc db) {
    normalizeDatabase(db);
    svc.vars['DATABASE_URL'] = '\${{${db.name}.DATABASE_URL}}';
    if (db.dbEngine == 'redis') return;
    svc.vars['DB_CONNECTION'] = switch (db.dbEngine) {
      'postgresql' => 'pgsql', 'sqlite' => 'sqlite', _ => 'mysql',
    };
    if (db.dbEngine == 'sqlite') {
      svc.vars['DB_DATABASE'] = '\${{${db.name}.SQLITE_PATH}}';
      return;
    }
    svc.vars['DB_HOST'] = '\${{${db.name}.HOST}}';
    svc.vars['DB_PORT'] = '\${{${db.name}.PORT}}';
    svc.vars['DB_DATABASE'] = '\${{${db.name}.NAME}}';
    svc.vars['DB_USERNAME'] = '\${{${db.name}.USER}}';
    svc.vars['DB_PASSWORD'] = '\${{${db.name}.PASSWORD}}';
  }
  // Real start script per engine, with a per-service data directory under
  // /root/data/<service> so two databases never share one datadir. The
  // script creates the database/user and applies the password on every
  // start, so a password changed in Settings takes effect on redeploy.
  String dbCommand(Svc t) {
    final name = t.name;
    return switch (t.dbEngine) {
      'mariadb' => """
export HOSTNAME=railhost
mkdir -p /root/data/$name /run/mysqld /tmp
# Repair hostname resolution inside the guest before MariaDB tools run.
# Older rootfs installs may lack localhost in /etc/hosts, which made
# mariadb-install-db abort in resolveip before privilege tables existed.
grep -Eq '^127\.0\.0\.1[[:space:]].*localhost' /etc/hosts 2>/dev/null || echo '127.0.0.1 localhost railhost' >> /etc/hosts
grep -Eq '^::1[[:space:]].*localhost' /etc/hosts 2>/dev/null || echo '::1 localhost ip6-localhost ip6-loopback' >> /etc/hosts
echo railhost > /etc/hostname 2>/dev/null || true
DATADIR=/root/data/$name/mysql
ADMIN=\$(command -v mariadb-admin || command -v mysqladmin)
CLIENT=\$(command -v mariadb || command -v mysql)
INSTALL=\$(command -v mariadb-install-db || command -v mysql_install_db)
privilege_tables_ok() {
  [ -d "\$DATADIR/mysql" ] && { [ -e "\$DATADIR/mysql/db.MAD" ] || [ -e "\$DATADIR/mysql/db.frm" ] || [ -e "\$DATADIR/mysql/global_priv.MAD" ]; }
}
if ! privilege_tables_ok; then
  if [ -d "\$DATADIR" ] && [ -n "\$(ls -A "\$DATADIR" 2>/dev/null)" ]; then
    BACKUP="/root/data/$name/mysql.partial-\$(date +%Y%m%d%H%M%S)"
    echo "MariaDB data directory is incomplete (privilege tables missing). Moving it to \$BACKUP and initializing again..."
    mv "\$DATADIR" "\$BACKUP" || { echo "Could not move incomplete MariaDB data directory"; exit 1; }
  fi
  mkdir -p "\$DATADIR"
  echo "Initializing MariaDB data directory for $name..."
  if ! \$INSTALL --force --user=root --basedir=/usr --datadir="\$DATADIR" --tmpdir=/tmp --auth-root-authentication-method=normal --skip-test-db; then
    echo "MariaDB data directory initialization failed"
    exit 1
  fi
  if ! privilege_tables_ok; then
    echo "MariaDB initialization finished without privilege tables"
    exit 1
  fi
fi
echo "Starting MariaDB ($name) on port \$PORT..."
mariadbd --user=root --basedir=/usr --datadir="\$DATADIR" --tmpdir=/tmp --bind-address=127.0.0.1 --port=\$PORT --socket=/run/mysqld/$name.sock --pid-file=/run/mysqld/$name.pid --skip-name-resolve --innodb-buffer-pool-size=32M --innodb-use-native-aio=OFF --key-buffer-size=8M --table-open-cache=64 --max-connections=20 --thread-cache-size=4 --tmp-table-size=8M --max-heap-table-size=8M --sort-buffer-size=256K --read-buffer-size=256K --performance-schema=OFF &
PID=\$!
trap 'kill \$PID 2>/dev/null' TERM INT
for i in \$(seq 1 90); do
  \$ADMIN --socket=/run/mysqld/$name.sock -uroot ping >/dev/null 2>&1 && break
  MYSQL_PWD="\$MYSQLPASSWORD" \$ADMIN --socket=/run/mysqld/$name.sock -uroot ping >/dev/null 2>&1 && break
  kill -0 \$PID 2>/dev/null || { echo "MariaDB exited during startup"; exit 1; }
  sleep 1
done
SQL="CREATE DATABASE IF NOT EXISTS \\\`${t.dbName}\\\`; CREATE USER IF NOT EXISTS '${t.dbUser}'@'localhost' IDENTIFIED BY '\$MYSQLPASSWORD'; ALTER USER '${t.dbUser}'@'localhost' IDENTIFIED BY '\$MYSQLPASSWORD'; CREATE USER IF NOT EXISTS '${t.dbUser}'@'127.0.0.1' IDENTIFIED BY '\$MYSQLPASSWORD'; ALTER USER '${t.dbUser}'@'127.0.0.1' IDENTIFIED BY '\$MYSQLPASSWORD'; ALTER USER 'root'@'localhost' IDENTIFIED BY '\$MYSQLPASSWORD'; GRANT ALL PRIVILEGES ON \\\`${t.dbName}\\\`.* TO '${t.dbUser}'@'localhost'; GRANT ALL PRIVILEGES ON \\\`${t.dbName}\\\`.* TO '${t.dbUser}'@'127.0.0.1'; FLUSH PRIVILEGES;"
\$CLIENT --socket=/run/mysqld/$name.sock -uroot -e "\$SQL" 2>/dev/null || MYSQL_PWD="\$MYSQLPASSWORD" \$CLIENT --socket=/run/mysqld/$name.sock -uroot -e "\$SQL" || { echo "MariaDB setup failed"; kill \$PID 2>/dev/null; exit 1; }
echo "MariaDB ready: database ${t.dbName}, user ${t.dbUser}, port \$PORT"
wait \$PID
""",
      'postgresql' => """
mkdir -p /root/data/$name/postgres /run/postgresql /tmp
for d in /usr/lib/postgresql/*/bin; do PATH="\$d:\$PATH"; done; export PATH
chmod 755 /root /root/data /root/data/$name 2>/dev/null || true
grep -q '^railhost:' /etc/passwd || echo 'railhost:x:1000:1000:RailHost:/root:/bin/sh' >> /etc/passwd
grep -q '^railhost:' /etc/group || echo 'railhost:x:1000:' >> /etc/group
chown -R 1000:1000 /root/data/$name /run/postgresql 2>/dev/null || true
chmod 700 /root/data/$name/postgres 2>/dev/null || true
run_pg() { if [ "\$(id -u)" = 0 ] && command -v setpriv >/dev/null 2>&1; then setpriv --reuid=1000 --regid=1000 --clear-groups "\$@"; else "\$@"; fi; }
if [ ! -s /root/data/$name/postgres/PG_VERSION ]; then
  echo "Initializing PostgreSQL data directory for $name..."
  printf '%s' "\$PGPASSWORD" > /tmp/pgpass-$name; chmod 600 /tmp/pgpass-$name
  run_pg initdb -D /root/data/$name/postgres -U ${t.dbUser} --pwfile=/tmp/pgpass-$name --auth-host=scram-sha-256 --auth-local=trust
  rm -f /tmp/pgpass-$name
fi
echo "Starting PostgreSQL ($name) on port \$PORT..."
run_pg postgres -D /root/data/$name/postgres -p \$PORT -h 127.0.0.1 -k /run/postgresql &
PID=\$!
trap 'kill \$PID 2>/dev/null' TERM INT
for i in \$(seq 1 90); do
  pg_isready -h 127.0.0.1 -p \$PORT >/dev/null 2>&1 && break
  kill -0 \$PID 2>/dev/null || { echo "PostgreSQL exited during startup"; exit 1; }
  sleep 1
done
# PGPASSWORD arrives in the process environment
psql -X -v ON_ERROR_STOP=1 -h 127.0.0.1 -p \$PORT -U ${t.dbUser} -d postgres -tc "SELECT 1 FROM pg_database WHERE datname='${t.dbName}'" | grep -q 1 || psql -X -v ON_ERROR_STOP=1 -h 127.0.0.1 -p \$PORT -U ${t.dbUser} -d postgres -c 'CREATE DATABASE "${t.dbName}"'
psql -X -v ON_ERROR_STOP=1 -h 127.0.0.1 -p \$PORT -U ${t.dbUser} -d postgres -c "ALTER USER ${t.dbUser} PASSWORD '\$PGPASSWORD'" || { echo "PostgreSQL setup failed"; kill \$PID 2>/dev/null; exit 1; }
echo "PostgreSQL ready: database ${t.dbName}, user ${t.dbUser}, port \$PORT"
wait \$PID
""",
      'redis' => 'mkdir -p /root/data/$name && echo "Redis ready: 127.0.0.1:\$PORT (password required)" && exec redis-server --bind 127.0.0.1 --port \$PORT --protected-mode yes --requirepass "\$REDISPASSWORD" --dir /root/data/$name --dbfilename dump.rdb',
      _ => 'mkdir -p /root/data/$name && sqlite3 /root/data/$name/${t.dbName}.db "PRAGMA journal_mode=WAL;" && echo "SQLite ready: /root/data/$name/${t.dbName}.db" && sleep infinity',
    };
  }
  Svc createDatabase(String engine) {
    final base = switch (engine) {
      'mariadb' => 'mariadb', 'postgresql' => 'postgresql',
      'redis' => 'redis', _ => 'sqlite',
    };
    var name = base; var i = 2;
    while (services.any((s) => s.name == name)) { name = '$base-${i++}'; }
    final port = engine == 'sqlite' ? 0 : randomFreePort();
    final svc = Svc('s${DateTime.now().millisecondsSinceEpoch}', name, 'Database', port, '',
        engine: engine, projectId: activeProject.id);
    normalizeDatabase(svc, refreshVars: true);
    svc.appliedVars = Map.from(svc.vars);
    services.add(svc);
    log('Created ${svc.engineLabel} database service $name');
    save();
    return svc;
  }
  // Service names become folder names; two services whose names
  // sanitize to the same slug would share a folder and kill each
  // other's processes. Always allocate a unique slug.
  String uniqueServiceName(String raw, {String? excludeId}) {
    var base = raw.trim().toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (base.isEmpty) base = 'service';
    String slug(String n) => n.trim().toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final taken = services
        .where((x) => x.id != excludeId)
        .map((x) => slug(x.name))
        .toSet();
    if (!taken.contains(base)) return base;
    for (var i = 2; ; i++) {
      if (!taken.contains('$base-$i')) return '$base-$i';
    }
  }
  Map<String, String> resolveVars(Svc svc) {
    final all = {...sharedVarsFor(svc), ...svc.vars};
    final ref = RegExp(r'\$\{\{([\w-]+)\.(\w+)}}');
    return all.map((k, v) => MapEntry(k, v.replaceAllMapped(ref, (m) {
      final t = services.where((s) => s.name == m.group(1)).firstOrNull;
      if (t == null) return '';
      if (t.isDatabase) normalizeDatabase(t);
      return switch (m.group(2)) {
        'DATABASE_URL' || 'MYSQL_URL' || 'REDIS_URL' => dbUrl(t),
        'DATABASE_PUBLIC_URL' => dbUrl(t),
        'HOST' || 'PGHOST' || 'MYSQLHOST' || 'REDISHOST' => '127.0.0.1',
        'PORT' || 'PGPORT' || 'MYSQLPORT' || 'REDISPORT' => '${t.port}',
        'USER' || 'PGUSER' || 'MYSQLUSER' || 'POSTGRES_USER' || 'REDISUSER' => t.dbUser,
        'PASSWORD' || 'PGPASSWORD' || 'MYSQLPASSWORD' ||
        'MYSQL_ROOT_PASSWORD' || 'POSTGRES_PASSWORD' || 'REDISPASSWORD' => t.dbPassword,
        'NAME' || 'DATABASE' || 'PGDATABASE' || 'MYSQLDATABASE' ||
        'POSTGRES_DB' => t.dbName,
        'SQLITE_PATH' => '/root/data/${t.name}/${t.dbName}.db',
        _ => '',
      };
    })));
  }
  bool varsStaged(Svc svc) {
    // No banner while this service is deploying: the changes are
    // already being applied, and deploy() clears the staged state
    // when the attempt starts (see below).
    if (deploying.contains(svc.id)) return false;
    final wanted = {...sharedVarsFor(svc), ...svc.vars};
    if (wanted.length != svc.appliedVars.length) return true;
    return wanted.entries.any((e) => svc.appliedVars[e.key] != e.value);
  }
  // The current variables are the ones this deploy attempt applies.
  // Marking them attempted up front means a failed deploy does not
  // bring the banner back; only a later edit stages changes again.
  void markVarsAttempted(Svc svc) {
    svc.appliedVars = {...sharedVarsFor(svc), ...svc.vars};
  }

  // ---- .env <-> Variables sync (both ways) ----
  // Variables -> .env: written on every variable change and on deploy.
  // .env -> Variables: detected by content hash. If the file changed
  // outside RailHost (Explorer edit, import), its values win. If .env is
  // missing, an example file (.env.example/.sample/.template/.text/.dist
  // or the old .env.railhost-ignored) is copied to .env and imported,
  // without overwriting variables the user already set. If there is no
  // example either, .env is generated when the first variable is created.
  // Projects that never use .env simply keep Variables as process env.
  Future<String> syncEnvFromFile(Svc svc, {bool force = false}) async {
    if (svc.isDatabase || !installed) return '';
    Future<String?> read(String path) async {
      try {
        final r = await engine.invokeMethod('readFile',
            {'service': svc.name, 'path': path});
        return r?.toString();
      } catch (_) { return null; }
    }
    var content = await read('.env');
    var source = '.env';
    if (content == null) {
      for (final ex in ['.env.railhost-ignored', '.env.example',
          '.env.sample', '.env.template', '.env.text', '.env.dist']) {
        content = await read(ex);
        if (content != null) { source = ex; break; }
      }
      if (content == null) {
        if (svc.vars.isNotEmpty) await syncEnvToFile(svc);
        return svc.vars.isEmpty
            ? 'No .env yet. It is generated when you create a variable.'
            : '.env generated from Variables.';
      }
      // Copy the example to a real .env, keeping existing Variables
      // and the example's comments/structure.
      final imported = parseEnv(content, skipEmpty: true);
      for (final e in imported.entries) {
        svc.vars.putIfAbsent(e.key, () => e.value);
      }
      await syncEnvToFile(svc, existing: content);
      log('Copied $source to .env for ${svc.name} and synced Variables');
      await save();
      return '$source copied to .env; Variables synced.';
    }
    final hash = envHashOf(content);
    if (force || (svc.envHash.isNotEmpty && hash != svc.envHash)) {
      // File changed outside the Variables page: file wins.
      svc.vars = parseEnv(content);
      svc.envHash = hash;
      await save();
      return '.env changed; Variables updated from file.';
    }
    if (svc.envHash.isEmpty) {
      // First sync with both present: merge, existing Variables win,
      // then write the merged result back so both sides match.
      final imported = parseEnv(content, skipEmpty: true);
      for (final e in imported.entries) {
        svc.vars.putIfAbsent(e.key, () => e.value);
      }
      await syncEnvToFile(svc);
      await save();
      return '.env and Variables synced.';
    }
    return '.env and Variables are in sync.';
  }
  Future<String?> readEnvFile(Svc svc) async {
    try {
      final r = await engine.invokeMethod('readFile',
          {'service': svc.name, 'path': '.env'});
      return r?.toString();
    } catch (_) {
      return null;
    }
  }

  // Variables -> .env, merged into the existing file so comments,
  // blank lines and ordering are preserved. [existing] overrides the
  // file read (example copy, raw editor text).
  // Last .env sync error per service, shown in Variables instead of
  // silently claiming sync.
  final Map<String, String> envSyncError = {};
  Future<String?> syncEnvToFile(Svc svc, {String? existing}) async {
    if (svc.isDatabase || !installed) return null;
    final current = existing ?? await readEnvFile(svc);
    // .env gets resolved values (shared variables included), never
    // raw ${{service.KEY}} references a framework would read literally.
    final resolved = resolveVars(svc);
    final content =
        current == null ? formatEnv(resolved) : mergeEnv(current, resolved);
    try {
      await engine.invokeMethod('writeFile',
          {'service': svc.name, 'path': '.env', 'content': content});
      svc.envHash = envHashOf(content);
      envSyncError.remove(svc.id);
      return null;
    } catch (e) {
      envSyncError[svc.id] = '.env sync failed: $e';
      notifyListeners();
      return envSyncError[svc.id];
    }
  }

  // ---- Networking ----
  // Returns a warning when the port cannot be used, else null. A port
  // already used by another RailHost service, or listening in another
  // app, is rejected at Save time instead of failing at deploy.
  Future<String?> portWarning(Svc svc, int port) async {
    if (port <= 0 || port > 65535) return 'Port must be 1-65535.';
    final other = services.where((x) => x != svc &&
        (x.port == port || x.proxyPort == port)).firstOrNull;
    if (other != null) {
      return 'Port $port is already used by ${other.name} / '
          'Port $port sudah dipakai oleh ${other.name}.';
    }
    if (!svc.isDatabase && port == svc.port) {
      return 'Port $port is this service\'s internal process port. '
          'Pick a different public port.';
    }
    if (port != publicPort(svc)) {
      try {
        final free = await engine.invokeMethod('portFree', {'port': port}) == true;
        if (!free) {
          return 'Port $port is already used by another app / '
              'Port $port sudah dipakai aplikasi lain.';
        }
      } catch (_) {}
    }
    return null;
  }
  // Save port is its own action: it moves ONLY the public address
  // to exactly the candidate in the field. The internal process
  // port, the running process and its data are untouched, so no
  // redeploy is needed; the proxy rebinds to the new public port.
  // Databases have no proxy: their port itself moves and a running
  // database restarts on it.
  Future<String?> savePublicPort(Svc svc, int newPort) async {
    if (newPort < 1024 || newPort > 65535) {
      return 'Port must be between 1024 and 65535.';
    }
    final warning = await portWarning(svc, newPort);
    if (warning != null) return warning;
    if (newPort == publicPort(svc)) return null;
    await stopExposure(svc);
    if (svc.isDatabase) {
      svc.port = newPort;
      normalizeDatabase(svc, refreshVars: true);
      log('Public port for ${svc.name} saved: $newPort');
      await save();
      if (running[svc.id] == true) await deploy(svc, 'Port changed');
      return null;
    }
    svc.proxyPort = newPort;
    log('Public port for ${svc.name} saved: $newPort '
        '(internal process port ${svc.port} unchanged)');
    await save();
    if (running[svc.id] == true) {
      try {
        await engine.invokeMethod('ensureProxy',
            {'id': svc.id, 'port': svc.port, 'proxyPort': svc.proxyPort});
      } catch (_) {}
    }
    notifyListeners();
    return null;
  }

  // ---- Tunnel choices ----
  // No-login: Cloudflare quick tunnel and localhost.run. Own token:
  // ngrok. The tunnel process runs in Ubuntu; its public URL is read
  // from its log lines.
  //
  // A provider can hang, so each attempt has a hard timeout, live
  // progress + log lines are shown in Settings, the user can cancel,
  // and a failed no-login provider automatically retries the other
  // no-login provider before reporting an error with the last log.
  static const tunnelChoices = <String, String>{
    'cloudflare': 'Cloudflare quick tunnel - no login, random address',
    'localhost.run': 'localhost.run - no login, random address',
    'ngrok': 'ngrok - needs your own token, random address',
  };
  // Tunnel provider -> tool that installs into Ubuntu on demand.
  // Explicit Install button in Settings > Networking instead of
  // bundling binaries in the APK. Not shown on the Packages page.
  static const tunnelPackages = <String, String>{
    'cloudflare': 'Cloudflared',
    'localhost.run': 'OpenSSH client',
    'ngrok': 'ngrok',
  };
  Pkg? tunnelPackage(String provider) {
    final name = tunnelPackages[provider];
    for (final pkg in tunnelToolPackages) {
      if (pkg.name == name) return pkg;
    }
    return null;
  }
  bool tunnelInstalled(String provider) {
    final pkg = tunnelPackage(provider);
    return pkg != null && (pkgStatus[pkg.name] ?? '').isNotEmpty;
  }
  // Per-provider hard timeout; mutable so tests can shorten it.
  Duration tunnelAttemptTimeout = const Duration(seconds: 45);
  final Set<String> tunnelBusy = {};
  final Set<String> tunnelCancel = {};
  final Map<String, String> tunnelStatus = {};
  final Map<String, List<String>> tunnelLog = {};
  final Map<String, String> tunnelError = {};
  final Set<String> customBusy = {};
  final Set<String> customCancel = {};
  final Map<String, String> customStatus = {};
  final Map<String, List<String>> customLog = {};
  final Map<String, String> customError = {};
  // Injectable for tests; production probes the real https hostname.
  Future<int?> Function(String host)? customDomainProbe;

  // Public URL extraction is provider-specific. A generic regex
  // returned https://admin.localhost.run (the account login page
  // mentioned in localhost.run's banner) as the tunnel URL, while the
  // real address is the *.app.lhr.life host named later in the log,
  // sometimes without an https:// prefix.
  static String? extractTunnelUrl(String provider, List<String> lines) {
    final pattern = switch (provider) {
      'cloudflare' =>
        RegExp(r'https://[A-Za-z0-9-]+\.trycloudflare\.com'),
      'localhost.run' => RegExp(
          r'(?:https://)?([A-Za-z0-9-]+\.(?:app\.)?lhr\.(?:life|rocks))'),
      'ngrok' =>
        RegExp(r'https://[A-Za-z0-9.-]+\.ngrok(?:-free)?\.(?:app|io)'),
      _ => RegExp(r'(?!)'), // unknown/removed provider: never a URL
    };
    for (final line in lines) {
      final m = pattern.firstMatch(line);
      if (m == null) continue;
      final host = provider == 'localhost.run' ? m.group(1)! : null;
      return host != null ? 'https://$host' : m.group(0)!;
    }
    return null;
  }

  // Tunnels forward to the stable public proxy port (the LAN address
  // the user sees), not the internal process port: the proxy rebinds
  // the same port across restarts/redeploys, so an open tunnel keeps
  // working when the process port moves. Databases have no proxy.
  int tunnelTargetPort(Svc svc) =>
      (!svc.isDatabase && svc.proxyPort > 0) ? svc.proxyPort : svc.port;

  String tunnelCommand(Svc svc, [String? provider]) {
    final port = tunnelTargetPort(svc);
    return switch (provider ?? svc.tunnelChoice) {
      'cloudflare' =>
        'command -v cloudflared >/dev/null 2>&1 || { echo "Installing cloudflared..."; '
        'curl -fsSL --connect-timeout 15 --max-time 180 -o /usr/local/bin/cloudflared https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64 && chmod +x /usr/local/bin/cloudflared; }; '
        'echo "Connecting to Cloudflare quick tunnel..."; '
        'exec cloudflared tunnel --no-autoupdate --url http://127.0.0.1:$port',
      'localhost.run' =>
        'command -v ssh >/dev/null 2>&1 || { echo "Installing openssh-client..."; '
        'apt-get -o APT::Sandbox::User=root update && DEBIAN_FRONTEND=noninteractive apt-get -o APT::Sandbox::User=root install -y openssh-client; }; '
        'echo "Connecting to localhost.run..."; '
        'exec ssh -o StrictHostKeyChecking=no -o ConnectTimeout=15 -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -R 80:127.0.0.1:$port nokey@localhost.run',
      'ngrok' =>
        'command -v ngrok >/dev/null 2>&1 || { echo "Installing ngrok..."; '
        'curl -fsSL https://ngrok-agent.s3.amazonaws.com/ngrok.asc | tee /etc/apt/trusted.gpg.d/ngrok.asc >/dev/null; '
        'echo "deb https://ngrok-agent.s3.amazonaws.com buster main" > /etc/apt/sources.list.d/ngrok.list; '
        'apt-get -o APT::Sandbox::User=root update && DEBIAN_FRONTEND=noninteractive apt-get -o APT::Sandbox::User=root install -y ngrok; }; '
        'ngrok config add-authtoken "\$NGROK_AUTHTOKEN"; '
        'echo "Connecting to ngrok..."; '
        'exec ngrok http $port --log=stdout',
      _ =>
        'command -v cloudflared >/dev/null 2>&1 || { echo "Installing cloudflared..."; '
        'curl -fsSL --connect-timeout 15 --max-time 180 -o /usr/local/bin/cloudflared https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64 && chmod +x /usr/local/bin/cloudflared; }; '
        'echo "Connecting to Cloudflare quick tunnel..."; '
        'exec cloudflared tunnel --no-autoupdate --url http://127.0.0.1:$port',
    };
  }

  Future<bool> _tunnelAttempt(Svc svc, String provider) async {
    final label = tunnelChoices[provider]!.split(' -').first;
    final tid = 'tunnel-${svc.id}-$provider';
    tunnelStatus[svc.id] = 'Opening $label…';
    tunnelLog[svc.id] = [];
    notifyListeners();
    final ok = await engine.invokeMethod('start', {
      'id': tid, 'name': 'tunnel-${svc.name}', 'port': 0,
      'command': tunnelCommand(svc, provider),
        'env': provider == 'ngrok'
            ? {'NGROK_AUTHTOKEN': svc.ngrokToken}
            : <String, String>{},
    }) == true;
    if (!ok) {
      tunnelLog[svc.id] = ['Tunnel process did not start.'];
      return false;
    }
    for (var i = 0; i < tunnelAttemptTimeout.inSeconds; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (tunnelCancel.contains(svc.id)) {
        tunnelLog[svc.id] = [...?tunnelLog[svc.id], 'Cancelled by user.'];
        await _stopTunnelProcess(svc);
        return false;
      }
      List<String> lines = [];
      try {
        lines = List<String>.from(
            await engine.invokeMethod('logs', {'id': tid}) ?? []);
      } catch (_) {}
      final maskedLines = maskSecretLines(lines);
        tunnelLog[svc.id] = maskedLines.length > 8
            ? maskedLines.sublist(maskedLines.length - 8)
            : maskedLines;
      tunnelStatus[svc.id] =
          'Opening $label… ${i + 1}s / ${tunnelAttemptTimeout.inSeconds}s'
          '${lines.isEmpty ? '' : ' — ${lines.last}'}';
      notifyListeners();
      final url = extractTunnelUrl(provider, lines);
      if (url != null) {
        // A printed URL is not proof: a provider can print it before
        // its relay is ready and die right after. Require the tunnel
        // process to still be alive.
        await Future<void>.delayed(const Duration(seconds: 2));
        var stillAlive = true;
        try {
          stillAlive = await engine.invokeMethod('running', {
            'id': tid, 'name': 'tunnel-${svc.name}', 'port': 0}) == true;
        } catch (_) {}
        if (!stillAlive) {
          tunnelLog[svc.id] = [
            ...lines,
            '$label printed $url then exited; trying another provider.',
          ];
          return false;
        }
        svc.tunnelUrl = url;
        svc.tunnelChoice = provider;
        tunnelStatus[svc.id] = 'Tunnel open via $label.';
        tunnelError.remove(svc.id);
        notifyListeners();
        return true;
      }
      var alive = true;
      try {
        alive = await engine.invokeMethod('running', {
          'id': tid, 'name': 'tunnel-${svc.name}', 'port': 0}) == true;
      } catch (_) {}
      if (!alive && i > 3) {
        tunnelLog[svc.id] = [...lines, '$label exited before giving a public URL.'];
        return false;
      }
    }
    tunnelLog[svc.id] = [
      ...?tunnelLog[svc.id],
      '$label timed out after ${tunnelAttemptTimeout.inSeconds}s with no public URL.',
    ];
    await _stopTunnelProcess(svc);
    return false;
  }

  Future<void> _stopTunnelProcess(Svc svc) async {
    // Attempts run under per-provider ids; stopping only the legacy
    // id left failed/zombie tunnels alive,
    // holding connections while the UI said the tunnel was closed.
    for (final id in [
      'tunnel-${svc.id}',
      for (final p in tunnelChoices.keys) 'tunnel-${svc.id}-$p',
    ]) {
      try {
        await engine.invokeMethod('stop', {
          'id': id, 'name': 'tunnel-${svc.name}', 'port': 0});
      } catch (_) {}
    }
  }

  Future<void> startTunnel(Svc svc) async {
    if (!tunnelBusy.add(svc.id)) return;
    tunnelCancel.remove(svc.id);
    tunnelError.remove(svc.id);
    svc.tunnelUrl = '';
    notifyListeners();
    // Truthful status first: probe the real process port instead of
    // trusting the cached Online/Stopped flag. Opening a tunnel to a
    // stopped service only produced a public URL that never connects.
    ensureProxyPort(svc);
    var answering = svc.port <= 0;
    try {
      if (!svc.isDatabase && svc.proxyPort > 0) {
        await engine.invokeMethod('ensureProxy',
            {'id': svc.id, 'port': svc.port, 'proxyPort': svc.proxyPort});
      }
      if (svc.port > 0) {
        answering = await engine.invokeMethod('probe', {
              'port': svc.port,
              'path': normalizeHealthPath(svc.health),
              'tcpOnly': svc.isDatabase,
              'strict': normalizeHealthPath(svc.health) != '/',
            }) ==
            true;
      }
    } catch (_) {}
    running[svc.id] = answering;
    if (!answering) {
      tunnelError[svc.id] =
          '${svc.name} is not answering on port ${svc.port} yet. '
          'Deploy it first until it is Online, then Start tunnel. / '
          'Deploy dulu sampai Online, baru Start tunnel.';
      tunnelStatus[svc.id] = '';
      tunnelBusy.remove(svc.id);
      notifyListeners();
      await save();
      return;
    }
    await _stopTunnelProcess(svc);
    try {
      // Chosen provider first; no-login failures retry the other
      // no-login providers. ngrok (own token) never auto-falls-back.
      final providers = svc.tunnelChoice == 'ngrok'
          ? ['ngrok']
          : [
              svc.tunnelChoice,
              ...['cloudflare', 'localhost.run']
                  .where((p) => p != svc.tunnelChoice),
            ];
      final failures = <String>[];
      for (final provider in providers) {
        if (tunnelCancel.contains(svc.id)) break;
        if (await _tunnelAttempt(svc, provider)) break;
        failures.add(provider);
        if (provider != providers.last && !tunnelCancel.contains(svc.id)) {
          final label = tunnelChoices[provider]!.split(' -').first;
          tunnelStatus[svc.id] = '$label failed; trying another provider…';
          log('Tunnel via $label failed for ${svc.name}; retrying another provider');
          notifyListeners();
          await _stopTunnelProcess(svc);
        }
      }
      if (svc.tunnelUrl.isEmpty) {
        final last = (tunnelLog[svc.id] ?? []).take(4).join('\n');
        tunnelError[svc.id] = tunnelCancel.contains(svc.id)
            ? 'Tunnel cancelled.'
            : 'Tunnel failed (${failures.join(', ')}). Last log:\n$last\n'
                'Check the phone internet connection, then Retry or pick another provider.';
        tunnelStatus[svc.id] = '';
        log('Tunnel failed for ${svc.name}: ${failures.join(', ')}');
      } else {
        log('Tunnel open for ${svc.name}: ${svc.tunnelUrl}');
      }
    } catch (e) {
      tunnelError[svc.id] = 'Tunnel failed: $e';
      tunnelStatus[svc.id] = '';
      log('Tunnel failed for ${svc.name}: $e');
    }
    tunnelBusy.remove(svc.id);
    tunnelCancel.remove(svc.id);
    notifyListeners();
    await save();
  }

  void cancelTunnel(Svc svc) {
    tunnelCancel.add(svc.id);
    tunnelStatus[svc.id] = 'Cancelling tunnel…';
    notifyListeners();
  }

  Future<void> stopTunnel(Svc svc) async {
    await _stopTunnelProcess(svc);
    svc.tunnelUrl = '';
    tunnelStatus.remove(svc.id);
    tunnelError.remove(svc.id);
    tunnelLog.remove(svc.id);
    log('Tunnel closed for ${svc.name}');
    notifyListeners();
    await save();
  }
  // ---- Custom domain (Cloudflare named tunnel) ----
  // DNS alone cannot reach a phone behind NAT/CGNAT: a CNAME can only
  // point at a public edge. The named tunnel is that bridge, the
  // phone equivalent of Railway's CNAME to its edge: cloudflared
  // dials OUT to Cloudflare, and Cloudflare routes the hostname
  // through that connection to localhost:<stable public port>.
  String customDomainUrl(Svc svc) =>
      svc.customDomain.isEmpty ? '' : 'https://${svc.customDomain}';
  String? customDomainWarning(Svc svc, String raw) {
    if (raw.trim().isEmpty) return null;
    final host = normalizeCustomDomain(raw);
    if (host.isEmpty) {
      return 'Hostname tidak valid. Contoh: app.example.com '
          '(tanpa https://, tanpa port).';
    }
    final other = services
        .where((x) => x != svc && x.customDomain == host).firstOrNull;
    if (other != null) {
      return '$host sudah dipakai oleh ${other.name}. '
          'Satu hostname hanya untuk satu service.';
    }
    return null;
  }
  // The token must never reach a log, activity entry or screenshot.
  List<String> sanitizeCustomLog(Svc svc, List<String> lines) {
    final token = svc.cfTunnelToken;
    return lines.map((l) => token.isEmpty
        ? l
        : l.replaceAll(token, '[token disembunyikan]')).toList();
  }
  String customTunnelCommand() =>
      'command -v cloudflared >/dev/null 2>&1 || { echo "Installing cloudflared..."; '
      'curl -fsSL --connect-timeout 15 --max-time 180 -o /usr/local/bin/cloudflared https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64 && chmod +x /usr/local/bin/cloudflared; }; '
      'echo "Connecting custom domain tunnel..."; '
      // Token travels in TUNNEL_TOKEN env, never in this command
      // string, so it cannot appear in the process list or logs.
      'exec cloudflared tunnel --no-autoupdate run';
  Future<int?> probeCustomDomain(String host) async {
    if (customDomainProbe != null) return customDomainProbe!(host);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.https(host, '/'))
          .timeout(const Duration(seconds: 10));
      req.followRedirects = false;
      final res = await req.close().timeout(const Duration(seconds: 10));
      await res.drain<void>().timeout(const Duration(seconds: 5),
          onTimeout: () {});
      return res.statusCode;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
  Future<void> _stopCustomProcess(Svc svc) async {
    try {
      await engine.invokeMethod('stop', {
        'id': 'custom-${svc.id}', 'name': 'custom-${svc.name}', 'port': 0});
    } catch (_) {}
  }
  // One place that closes every public exposure of a service:
  // quick tunnel (all providers) and custom-domain tunnel. Stop,
  // delete, rename and port change all call this, so a public URL
  // can never outlive the service or expose whoever reuses its port.
  Future<void> stopExposure(Svc svc) async {
    tunnelCancel.add(svc.id);
    customCancel.add(svc.id);
    await _stopTunnelProcess(svc);
    await _stopCustomProcess(svc);
    svc.tunnelUrl = '';
    svc.customTunnelRunning = false;
    tunnelStatus.remove(svc.id);
    tunnelError.remove(svc.id);
    tunnelLog.remove(svc.id);
    customStatus.remove(svc.id);
    customError.remove(svc.id);
    customLog.remove(svc.id);
  }
  Future<void> startCustomDomain(Svc svc) async {
    if (!customBusy.add(svc.id)) return;
    customCancel.remove(svc.id);
    customError.remove(svc.id);
    final warning = customDomainWarning(svc, svc.customDomain);
    if (svc.customDomain.isEmpty || warning != null) {
      customError[svc.id] = warning ??
          'Isi hostname dulu, misalnya app.example.com.';
      customBusy.remove(svc.id);
      notifyListeners();
      return;
    }
    if (svc.cfTunnelToken.isEmpty) {
      customError[svc.id] = 'Isi token tunnel dari dashboard Cloudflare '
          'dulu. Token hanya disimpan di HP ini, jangan kirim ke chat.';
      customBusy.remove(svc.id);
      notifyListeners();
      return;
    }
    // Same truthful gate as quick tunnels: no tunnel to a dead service.
    ensureProxyPort(svc);
    var answering = svc.port <= 0;
    try {
      if (!svc.isDatabase && svc.proxyPort > 0) {
        await engine.invokeMethod('ensureProxy',
            {'id': svc.id, 'port': svc.port, 'proxyPort': svc.proxyPort});
      }
      if (svc.port > 0) {
        answering = await engine.invokeMethod('probe', {
              'port': svc.port,
              'path': normalizeHealthPath(svc.health),
              'tcpOnly': svc.isDatabase,
              'strict': normalizeHealthPath(svc.health) != '/',
            }) == true;
      }
    } catch (_) {}
    running[svc.id] = answering;
    if (!answering) {
      customError[svc.id] = '${svc.name} belum menjawab di port '
          '${svc.port}. Deploy dulu sampai Online, baru Start custom domain.';
      customBusy.remove(svc.id);
      notifyListeners();
      await save();
      return;
    }
    await _stopCustomProcess(svc);
    customStatus[svc.id] = 'Membuka tunnel ${svc.customDomain}…';
    customLog[svc.id] = [];
    notifyListeners();
    final tid = 'custom-${svc.id}';
    var connected = false;
    try {
      final ok = await engine.invokeMethod('start', {
        'id': tid, 'name': 'custom-${svc.name}', 'port': 0,
        'command': customTunnelCommand(),
        'env': {'TUNNEL_TOKEN': svc.cfTunnelToken},
      }) == true;
      if (!ok) throw Exception('proses tunnel tidak mulai');
      for (var i = 0; i < 45 && !connected; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (customCancel.contains(svc.id)) break;
        List<String> lines = [];
        try {
          lines = List<String>.from(
              await engine.invokeMethod('logs', {'id': tid}) ?? []);
        } catch (_) {}
        lines = sanitizeCustomLog(svc, lines);
        customLog[svc.id] =
            lines.length > 8 ? lines.sublist(lines.length - 8) : lines;
        customStatus[svc.id] =
            'Membuka tunnel ${svc.customDomain}… ${i + 1}s / 45s';
        notifyListeners();
        if (lines.any((l) =>
            l.contains('Registered tunnel connection') ||
            l.contains('Connection') && l.contains('registered'))) {
          connected = true;
          break;
        }
        var alive = true;
        try {
          alive = await engine.invokeMethod('running', {
            'id': tid, 'name': 'custom-${svc.name}', 'port': 0}) == true;
        } catch (_) {}
        if (!alive && i > 3) break;
      }
    } catch (e) {
      customError[svc.id] = 'Custom domain gagal: $e';
    }
    if (customCancel.contains(svc.id)) {
      await _stopCustomProcess(svc);
      svc.customTunnelRunning = false;
      customStatus[svc.id] = '';
      customError[svc.id] = 'Custom domain dibatalkan.';
    } else if (!connected) {
      await _stopCustomProcess(svc);
      svc.customTunnelRunning = false;
      customStatus[svc.id] = '';
      customError[svc.id] ??= 'Tunnel belum tersambung ke Cloudflare. '
          'Cek token-nya benar dan tunnel di dashboard masih ada, '
          'lalu coba lagi. Log terakhir di atas.';
      log('Custom domain tunnel failed for ${svc.name} (${svc.customDomain})');
    } else {
      svc.customTunnelRunning = true;
      // Process connected is not proof the hostname works: probe the
      // real https address. 502/503/530 from Cloudflare means the
      // route/DNS/cert is not ready yet, reported honestly as pending.
      customStatus[svc.id] = 'Tunnel tersambung. Memeriksa '
          '${customDomainUrl(svc)}…';
      notifyListeners();
      int? code;
      for (var i = 0; i < 6; i++) {
        code = await probeCustomDomain(svc.customDomain);
        if (code != null && code < 500) break;
        await Future<void>.delayed(const Duration(seconds: 3));
      }
      if (code != null && code < 500) {
        customStatus[svc.id] = 'Custom domain bekerja: '
            '${customDomainUrl(svc)} menjawab (HTTP $code).';
        log('Custom domain open for ${svc.name}: ${customDomainUrl(svc)}');
      } else {
        customStatus[svc.id] = 'Tunnel tersambung, tetapi '
            '${customDomainUrl(svc)} belum menjawab'
            '${code == null ? '' : ' (HTTP $code)'}. Biasanya DNS/'
            'sertifikat/Public Hostname di Cloudflare belum siap. '
            'Cek langkah di panduan, tunggu beberapa menit, lalu '
            'tekan Verify.';
        log('Custom domain pending for ${svc.name}: ${svc.customDomain}');
      }
    }
    customBusy.remove(svc.id);
    customCancel.remove(svc.id);
    notifyListeners();
    await save();
  }
  Future<String> verifyCustomDomain(Svc svc) async {
    if (svc.customDomain.isEmpty) return 'Hostname belum diisi.';
    final code = await probeCustomDomain(svc.customDomain);
    if (code != null && code < 500) {
      return '${customDomainUrl(svc)} bekerja (HTTP $code).';
    }
    return '${customDomainUrl(svc)} belum menjawab'
        '${code == null ? ' (DNS/sertifikat belum siap atau tunnel mati)' : ' (HTTP $code dari Cloudflare)'}. '
        'Pastikan tunnel jalan, Public Hostname mengarah ke '
        'http://localhost:${publicPort(svc)}, lalu coba lagi.';
  }
  Future<void> stopCustomDomain(Svc svc) async {
    customCancel.add(svc.id);
    await _stopCustomProcess(svc);
    svc.customTunnelRunning = false;
    customStatus.remove(svc.id);
    customError.remove(svc.id);
    customLog.remove(svc.id);
    log('Custom domain tunnel closed for ${svc.name}');
    notifyListeners();
    await save();
  }

  Future<bool> deploy(Svc svc, [String trigger = 'Manual deploy']) async {
    // Single-instance guard, local and native: the UI engine and the
    // background engine each have their own Store, so only the
    // native claim stops both deploying the same service at once
    // (duplicate Building records, each killing the other's process).
    if (!deploying.add(svc.id)) return false;
    var claimed = false;
    try {
      try {
        claimed = await engine.invokeMethod('claimDeploy', {'id': svc.id}) != 0;
      } catch (_) { claimed = true; }
      if (!claimed) return false;
      final generation = deployGeneration[svc.id] ?? 0;
      // Clear staged variable changes as the attempt starts, not only
      // on success: the banner hides during the deploy and stays gone
      // if it fails. Editing a variable afterwards stages it again.
      markVarsAttempted(svc);
      notifyListeners();
      // A deploy the user asked for sets desired state; the restart
      // policy then owns crashes until a deliberate Stop. Only a
      // user-triggered deploy clears the restart budget: automatic
      // triggers (Restart policy, Auto-restart) count against it,
      // so a failing service cannot loop forever.
      svc.desiredRunning = true;
      for (final p in projects) {
        if (p.id == svc.projectId) p.touch();
      }
      const automatic = {'Restart policy', 'Auto-restart'};
      if (!automatic.contains(trigger)) {
        svc.restartAttempts = 0;
        svc.nextRestartAt = 0;
        healthFailures.remove(svc.id);
        healthFailureSince.remove(svc.id);
        memoryStrikes.remove(svc.id);
      }
      await _deploy(svc, trigger, generation);
      return running[svc.id] == true;
    } finally {
      deploying.remove(svc.id);
      if (claimed) {
        try { await engine.invokeMethod('releaseDeploy', {'id': svc.id}); }
        catch (_) {}
      }
    }
  }
  bool deployCancelled(Svc svc, int generation) =>
      (deployGeneration[svc.id] ?? 0) != generation || !svc.desiredRunning;
  // Copy the native live buffer into this deployment's own saved log.
  Future<void> snapshotDeploymentLogs(Deployment dep, Svc svc) async {
    try {
      final lines = List<String>.from(
          await engine.invokeMethod('logs', {'id': svc.id}) ?? []);
      if (lines.isNotEmpty) {
        final masked = maskSecretLines(lines);
        dep.logs = masked.length <= 2000
            ? masked : masked.sublist(masked.length - 2000);
      }
    } catch (_) {}
  }
  Future<void> _deploy(Svc svc, String trigger, int generation) async {
    final dep = Deployment('d${DateTime.now().millisecondsSinceEpoch}', svc.id,
        DateTime.now().millisecondsSinceEpoch, 'Building', trigger);
    deployments.insert(0, dep); notifyListeners();
    Future<bool> cancelled() async {
      if (deployCancelled(svc, generation)) return true;
      try {
        return await engine.invokeMethod('deployCancelled',
            {'id': svc.id}) == 1;
      } catch (_) { return false; }
    }
    // Start this deployment's log from empty so its snapshot contains
    // only its own output, never the previous deployment's.
    try { await engine.invokeMethod('clearLogs', {'id': svc.id}); } catch (_) {}
    // Defaults first, user variables override them. PORT is the exception:
    // if the user sets PORT, the service port follows it so the probe and
    // the address shown in the UI stay truthful (Node applications read PORT).
    if (svc.isDatabase) normalizeDatabase(svc, refreshVars: true);
    var userVars = resolveVars(svc);
    final userPort = int.tryParse(userVars['PORT'] ?? '');
    if (userPort != null && userPort > 0) svc.port = userPort;
    // Port stability: deploy/restart NEVER moves the service port.
    // It changes only via Random port/Save in Networking (or an
    // explicit PORT variable). A port held by another service fails
    // honestly instead of silently renumbering the address. A port
    // held by this service's own previous copy is freed by start().
    ensureProxyPort(svc);
    final clashSvc = services.where((x) => x != svc && svc.port > 0 &&
        (x.port == svc.port || x.proxyPort == svc.port)).firstOrNull;
    if (clashSvc != null) {
      dep.status = 'Failed';
      dep.logs = ['Deploy failed: port ${svc.port} is already used by '
          '${clashSvc.name}. Change it in Settings > Networking.'];
      log('Deploy failed for ${svc.name}: port ${svc.port} is already '
          'used by ${clashSvc.name}. Change it in Settings > Networking.');
      await save();
      return;
    }
    final env = <String, String>{
      'HOST': '0.0.0.0',
      'NODE_ENV': 'production',
      'RAILHOST_SERVICE_NAME': svc.name,
      'RAILHOST_ENVIRONMENT': environmentFor(svc),
      'RAILHOST_VOLUME_PATH': '/root/data/${svc.name}',
      ...userVars..removeWhere((k, v) => v.isEmpty),
      // PORT always follows the service port, even if a variable
      // tried to set another one.
      'PORT': '${svc.port}',
    };
    // Install the runtime the template needs before starting it. Ubuntu Base
    // ships without php/node/python3, so starting first only produced
    // "php: not found" while the deployment still read successful.
    final runtime = svc.isDatabase
        ? switch (svc.dbEngine) {
            'mariadb' => ('mariadbd', 'mariadb-server mariadb-client'),
            'postgresql' => ('psql', 'postgresql postgresql-client util-linux'),
            'redis' => ('redis-server', 'redis-server'),
            _ => ('sqlite3', 'sqlite3'),
          }
        : switch (svc.kind) {
            'PHP' || 'WordPress' => ('php',
                'php-cli php-mbstring php-xml php-curl php-zip php-mysql php-sqlite3 php-gd php-intl php-bcmath curl ca-certificates unzip git'),
            'Node.js' => ('node', 'nodejs npm'),
            'Python' || 'Static' => ('python3', 'python3 python3-venv python3-pip'),
            'Go' => ('go', 'golang-go'),
            _ => ('', ''),
          };
    var ok = false;
    var failureReason = '';
    try {
      if (runtime.$1.isNotEmpty) {
        dep.status = 'Building'; notifyListeners();
        final installed = await engine.invokeMethod('ensureRuntime',
            {'id': svc.id, 'binary': runtime.$1, 'packages': runtime.$2}) == true;
        if (!installed) throw Exception('runtime install failed');
      }
      // Framework template: create the scaffold on first deploy,
      // with progress in this deployment's log, then the normal
      // preparation below installs its dependencies.
      if (await cancelled()) throw Exception('deploy cancelled by Stop');
      if (svc.template.isNotEmpty) {
        dep.status = 'Building'; notifyListeners();
        final scaffolded = await engine.invokeMethod('installScript', {
          'id': svc.id,
          'script': templateScaffoldScript(svc.template, svc.name),
        }) == true;
        if (!scaffolded) throw Exception('template scaffold failed');
      }
      // .env and Variables stay in sync both ways: import an externally
      // changed .env (or copy .env.example) first, then write Variables
      // back to .env. System variables (PORT etc.) are process env only
      // and are not forced into the file.
      await syncEnvFromFile(svc);
      await syncEnvToFile(svc);
      env.addAll(resolveVars(svc)..removeWhere((k, v) => v.isEmpty));
      env['PORT'] = '${svc.port}';
      // Prepare whichever stack the files declare: JS install+build
      // (incl. devDependencies), Composer/Laravel, Python venv/Django.
      if (await cancelled()) throw Exception('deploy cancelled by Stop');
      if (svc.kind == 'Node.js' || svc.kind == 'PHP' ||
          svc.kind == 'Python' || svc.kind == 'WordPress') {
        dep.status = 'Building'; notifyListeners();
        final prepared = await engine.invokeMethod('prepareProject',
            {'id': svc.id, 'name': svc.name, 'kind': svc.kind, 'env': env}) == true;
        if (!prepared) throw Exception('project preparation failed');
        // Preparation may have generated values into .env (Laravel
        // APP_KEY). Import them into Variables and refresh the process
        // env, so the generated key is both visible and actually used
        // instead of the empty placeholder from .env.example.
        await syncEnvFromFile(svc);
        await syncEnvToFile(svc);
        env.addAll(resolveVars(svc)..removeWhere((k, v) => v.isEmpty));
        env['PORT'] = '${svc.port}';
      }
      // The process env is final now (including anything preparation
      // generated into .env and imported above). Snapshot it as the
      // attempted set; edits after the process starts stage again.
      markVarsAttempted(svc);
      // Create-empty services start with no files; seed the entry
      // file their start command expects (Node/Python included).
      final seed = switch (svc.kind) {
        'PHP' || 'WordPress' =>
          "test -f index.php || printf '%s' '<h1>${svc.name} is running on RailHost</h1>' > index.php; ",
        'Static' =>
          "test -f index.html || printf '%s' '<h1>${svc.name} is running on RailHost</h1>' > index.html; ",
        'Node.js' =>
          "test -f server.js || printf '%s' \"require('http').createServer((q,r)=>r.end('${svc.name} is running on RailHost')).listen(process.env.PORT||3000,'0.0.0.0')\" > server.js; ",
        'Go' =>
          "test -f main.go || printf '%s\\n' 'package main' 'import (\"fmt\"; \"net/http\"; \"os\")' 'func main(){ p:=os.Getenv(\"PORT\"); if p==\"\" { p=\"8080\" }; http.HandleFunc(\"/\", func(w http.ResponseWriter, r *http.Request){ fmt.Fprintln(w, \"${svc.name} is running on RailHost\") }); http.ListenAndServe(\":\"+p, nil) }' > main.go; test -f go.mod || go mod init ${svc.name} >/dev/null 2>&1; ",
        'Python' =>
          "test -f app.py || printf '%s\\n' 'import os,http.server' \"http.server.HTTPServer(('0.0.0.0',int(os.environ.get('PORT','8000'))),http.server.SimpleHTTPRequestHandler).serve_forever()\" > app.py; ",
        _ => '',
      };
      // Project-local tools first: .venv/bin/python3 and
      // node_modules/.bin binaries resolve in the start command.
      final cmd = 'mkdir -p /root/data/${svc.name} /root/apps/${svc.name} /tmp && cd /root/apps/${svc.name} && '
          'export PATH="\$PWD/.venv/bin:\$PWD/node_modules/.bin:\$PATH"; '
          '[ -x .venv/bin/python ] && export VIRTUAL_ENV="\$PWD/.venv"; $seed${svc.command}';
      if (await cancelled()) throw Exception('deploy cancelled by Stop');
      final started = await engine.invokeMethod('start', {'id': svc.id, 'name': svc.name, 'port': svc.port, 'proxyPort': svc.proxyPort, 'command': cmd, 'env': env}) == true;
      if (!started) throw Exception('process did not start');
      // Truthful status: Active only when the process stays alive and answers
      // on its port. Exiting early or never answering is Failed.
      // Require the NEW process to stay alive and answer twice, a second
      // apart. A single answer could come from a previous copy still
      // holding the port while the new one dies with EADDRINUSE.
      var answers = 0;
      // Database first start can take a while (package install already
      // done above, then datadir init + user creation). Wait for the
      // script's own ready line so Active means queries will work, not
      // merely that the port opened during setup.
      final waitLoops = svc.isDatabase ? 240 : 180;
      for (var i = 0; i < waitLoops && !ok; i++) {
        if (await cancelled()) { ok = false; break; }
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final alive = await engine.invokeMethod('running',
            {'id': svc.id, 'name': svc.name, 'port': svc.port}) == true;
        if (!alive) break;
        if (svc.port <= 0) { ok = true; break; }
        final answered = await engine.invokeMethod('probe', {
          'port': svc.port, 'path': normalizeHealthPath(svc.health),
          'tcpOnly': svc.kind == 'Database',
          'strict': normalizeHealthPath(svc.health) != '/',
        }) == true;
        var ready = answered;
        if (ready && svc.isDatabase && svc.dbEngine != 'redis') {
          final lines = List<String>.from(
              await engine.invokeMethod('logs', {'id': svc.id}) ?? []);
          ready = lines.any((l) => l.contains('${svc.engineLabel} ready:') ||
              l.contains('SQLite ready:'));
        }
        answers = ready ? answers + 1 : 0;
        if (answers >= 2) {
          await Future<void>.delayed(const Duration(seconds: 1));
          ok = await engine.invokeMethod('running',
              {'id': svc.id, 'name': svc.name, 'port': svc.port}) == true;
        }
      }
      if (!ok) {
        await engine.invokeMethod('stop',
            {'id': svc.id, 'name': svc.name, 'port': svc.port});
      }
    } catch (e) {
      ok = false;
      failureReason = maskSecrets('Deploy failed: $e');
    }
    if (!ok && failureReason.isEmpty && !await cancelled()) {
      failureReason = 'Deploy failed: process did not stay alive and '
          'answer on port ${svc.port}. See log lines above.';
    }
    // appliedVars was snapshotted when the attempt started (and when
    // the env was finalized), success or failure. Do not re-snapshot
    // here: an edit made while deploying must stage again.
    final wasCancelled = await cancelled();
    if (wasCancelled) {
      ok = false;
      try {
        await engine.invokeMethod('stop',
            {'id': svc.id, 'name': svc.name, 'port': svc.port});
      } catch (_) {}
    }
    await snapshotDeploymentLogs(dep, svc);
    if (failureReason.isNotEmpty &&
        !dep.logs.contains(failureReason)) {
      dep.logs = [...dep.logs, failureReason];
    }
    dep.status = wasCancelled ? 'Removed' : ok ? 'Active' : 'Failed';
    running[svc.id] = ok;
    svc.lastDeployAt = DateTime.now().millisecondsSinceEpoch;
    if (ok) {
      healthySince[svc.id] = svc.lastDeployAt;
      await engine.invokeMethod('foreground', {'on': true});
    }
    log(wasCancelled ? 'Deploy cancelled for ${svc.name} (Stop)'
        : ok
            ? 'Deployed ${svc.name}'
            : 'Deployment failed for ${svc.name}'
                '${dep.logs.isEmpty ? '' : ': ${dep.logs.last}'}');
    await save();
  }
  Svc addImported(Map<dynamic, dynamic> r) {
    var name = uniqueServiceName((r['name'] ?? 'my-app').toString());
    // Imported projects get a random port too; the detected standard
    // port (3000/8080/...) is exactly what collides with other apps.
    final port = randomFreePort();
    final svc = Svc('s${DateTime.now().millisecondsSinceEpoch}', name,
        (r['kind'] ?? 'Static').toString(), port, (r['command'] ?? '').toString(),
        projectId: activeProject.id);
    services.add(svc);
    ensureProxyPort(svc);
    log('Imported $name (${r['files']} files) as ${svc.kind} on port $port');
    save();
    return svc;
  }
  String pkgVersion(Pkg pkg) =>
      pkgVersions[pkg.name] ?? pkg.options.first.label;
  Future<void> refreshPackages() async {
    if (!installed) return;
    for (final pkg in [...packages, ...tunnelToolPackages]) {
      try {
        final r = Map<dynamic, dynamic>.from(await engine.invokeMethod(
            'packageStatus', {'binary': pkg.binary, 'versionCmd': pkg.versionCmd}) ?? {});
        pkgStatus[pkg.name] =
            r['installed'] == true ? (r['version'] ?? 'Installed').toString() : '';
      } catch (_) { pkgStatus[pkg.name] = ''; }
    }
    notifyListeners();
  }
  Future<void> installPackage(Pkg pkg) async {
    if (pkgBusy.contains(pkg.name)) return;
    final version = pkg.options.firstWhere(
        (v) => v.label == pkgVersion(pkg), orElse: () => pkg.options.first);
    pkgBusy.add(pkg.name);
    pkgLogs[pkg.name] = '';
    pkgMessage = 'Installing ${pkg.name} ${version.label}… '
        'first install can take a few minutes. You can switch pages; '
        'progress stays here.';
    notifyListeners();
    var ok = false;
    try {
      ok = await engine.invokeMethod('installScript', {
        'id': 'pkg-${pkg.name}',
        'script': version.script.isEmpty ? aptDo(pkg.packages) : version.script,
      }) == true;
    } catch (e) {
      pkgMessage = '${pkg.name} install failed: $e';
    }
    if (ok) {
      pkgMessage = '${pkg.name} ${version.label} installed. '
          'Deploy reuses it, no reinstall.';
    } else if (!pkgMessage.contains('failed:')) {
      pkgMessage = '${pkg.name} ${version.label} install failed. '
          'See the last log lines on its card.';
    }
    log(pkgMessage);
    pkgBusy.remove(pkg.name);
    await refreshPackages();
    notifyListeners();
  }
  // Services that would break if this package is removed, shown in
  // the uninstall confirmation so removal is never a surprise.
  List<Svc> servicesUsingPackage(Pkg pkg) => services.where((svc) {
        final cmd = svc.command.toLowerCase();
        return switch (pkg.name) {
          'PHP' => svc.kind == 'PHP' || svc.kind == 'WordPress',
          'Node.js' => svc.kind == 'Node.js',
          'Python 3' => svc.kind == 'Python' || svc.kind == 'Static',
          'Go' => svc.kind == 'Go',
          'MariaDB' => svc.isDatabase && svc.dbEngine == 'mariadb',
          'PostgreSQL' => svc.isDatabase && svc.dbEngine == 'postgresql',
          'SQLite' => svc.isDatabase && svc.dbEngine == 'sqlite',
          'Redis' => svc.isDatabase && svc.dbEngine == 'redis',
          'Cloudflared' => svc.tunnelChoice == 'cloudflare' ||
              svc.cfTunnelToken.isNotEmpty,
          'OpenSSH client' => svc.tunnelChoice == 'localhost.run',
          'ngrok' => svc.tunnelChoice == 'ngrok',
          _ => cmd.contains(pkg.binary),
        };
      }).toList();

  Future<void> uninstallPackage(Pkg pkg) async {
    if (pkgBusy.contains(pkg.name)) return;
    pkgBusy.add(pkg.name);
    pkgRemoving.add(pkg.name);
    pkgLogs[pkg.name] = '';
    pkgMessage = 'Uninstalling ${pkg.name}… service data in '
        '/root/data is not deleted.';
    notifyListeners();
    var ok = false;
    try {
      ok = await engine.invokeMethod('installScript', {
        'id': 'pkg-${pkg.name}',
        'script': uninstallScript(pkg),
      }) == true;
    } catch (e) {
      pkgMessage = '${pkg.name} uninstall failed: $e';
    }
    pkgBusy.remove(pkg.name);
    pkgRemoving.remove(pkg.name);
    await refreshPackages();
    final stillThere = (pkgStatus[pkg.name] ?? '').isNotEmpty;
    if (ok && !stillThere) {
      pkgMessage = '${pkg.name} uninstalled. Deploy reinstalls it '
          'automatically if a service needs it.';
    } else if (!pkgMessage.contains('failed:')) {
      pkgMessage = '${pkg.name} uninstall did not finish'
          '${stillThere ? ' (still installed: ${pkgStatus[pkg.name]})' : ''}. '
          'See the last log lines on its card.';
    }
    log(pkgMessage);
    notifyListeners();
  }
  // Full delete: process + tunnel + proxy, project folder (with .env),
  // data folder, deployments and variable references.
  // Nothing is left in Ubuntu, so re-importing the same project keeps
  // its real name instead of becoming name-2.
  // Returns an error message, or null when fully deleted. State is
  // only mutated after the native delete confirms, so a failure
  // never leaves the UI claiming a service is gone while its
  // folders/process remain.
  Future<String?> deleteService(Svc svc) async {
    final name = svc.name;
    tunnelBusy.remove(svc.id);
    customBusy.remove(svc.id);
    await stopExposure(svc);
    try {
      final r = Map<dynamic, dynamic>.from(
          await engine.invokeMethod('deleteService', {
        'id': svc.id, 'name': svc.name, 'port': svc.port,
      }) ?? {});
      if (r['ok'] != true) {
        final error = 'Delete incomplete for $name: '
            'app folder deleted=${r['appDeleted']}, '
            'data folder deleted=${r['dataDeleted']}. '
            'The service stays listed; try again.';
        log(error);
        return error;
      }
    } catch (e) {
      final error = 'Delete failed for $name: $e. '
          'The service stays listed; try again.';
      log(error);
      return error;
    }
    services.remove(svc);
    deployments.removeWhere((d) => d.svcId == svc.id);
    running.remove(svc.id);
    deploying.remove(svc.id);
    healthFailures.remove(svc.id);
    memoryStrikes.remove(svc.id);
    svc.restartAttempts = 0;
    svc.nextRestartAt = 0;
    healthySince.remove(svc.id);
    // Drop variable references to the deleted service from the rest.
    final ref = '\${{$name.';
    for (final other in services) {
      final stale = other.vars.entries
          .where((e) => e.value.contains(ref)).map((e) => e.key).toList();
      for (final k in stale) { other.vars.remove(k); other.appliedVars.remove(k); }
      if (stale.isNotEmpty) await syncEnvToFile(other);
    }
    for (final proj in projects) {
      proj.sharedVars.removeWhere((k, v) => v.contains(ref));
    }
    await scanOrphans();
    log('Deleted service $name completely: process, tunnel, '
        '/root/apps/$name, /root/data/$name and variables');
    await save();
    return null;
  }
  // Rename safely: folders move in Ubuntu and every ${{old.
  // reference in Variables/shared/applied is
  // rewritten. Returns an error message, or null on success. The
  // service is stopped by the native side; caller redeploys if it was
  // running. Port/proxyPort do not change on rename.
  Future<String?> renameService(Svc svc, String rawName) async {
    final newName = rawName.trim().toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (newName.isEmpty) return 'Service name is empty.';
    if (newName == svc.name) return null;
    if (services.any((x) => x != svc && x.name == newName)) {
      return 'Name $newName is already used by another service.';
    }
    final oldName = svc.name;
    await stopExposure(svc);
    try {
      final r = Map<dynamic, dynamic>.from(
          await engine.invokeMethod('renameService', {
        'id': svc.id, 'oldName': oldName, 'newName': newName,
        'port': svc.port,
      }) ?? {});
      if (r['ok'] != true) {
        return (r['error'] ?? 'Rename failed.').toString();
      }
    } catch (e) {
      return 'Rename failed: $e';
    }
    svc.name = newName;
    svc.tunnelUrl = '';
    running[svc.id] = false;
    final ref = '\${{$oldName.';
    final newRef = '\${{$newName.';
    String fix(String v) => v.replaceAll(ref, newRef);
    for (final other in services) {
      var changed = false;
      other.vars.updateAll((k, v) {
        final nv = fix(v); if (nv != v) changed = true; return nv;
      });
      other.appliedVars.updateAll((k, v) => fix(v));
      if (changed && other != svc) await syncEnvToFile(other);
    }
    for (final proj in projects) {
      proj.sharedVars.updateAll((k, v) => fix(v));
    }
    if (svc.isDatabase) normalizeDatabase(svc, refreshVars: true);
    await syncEnvToFile(svc);
    log('Renamed service $oldName to $newName (folders, references)');
    await save();
    return null;
  }
  Future<void> scanOrphans() async {
    if (!installed) { orphanFolders = []; return; }
    try {
      final r = await engine.invokeMethod('orphanScan',
          {'known': services.map((x) => x.name).toList()});
      orphanFolders = (r as List? ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) { orphanFolders = []; }
  }
  Future<List<String>> cleanupOrphans([List<String>? only]) async {
    try {
      final r = Map<dynamic, dynamic>.from(
          await engine.invokeMethod('cleanupOrphans', {
            'known': services.map((x) => x.name).toList(),
            'only': only ?? <String>[],
          }) ?? {});
      final removed = List<String>.from(r['removed'] ?? []);
      if (removed.isNotEmpty) {
        log('Cleaned orphan folders: ${removed.join(', ')}');
      }
      await scanOrphans();
      await save();
      return removed;
    } catch (_) { return []; }
  }
  Future<void> stop(Svc svc) async {
    // Deliberate stop: restart policy must never resurrect this, and
    // a deploy still building is cancelled instead of starting the
    // service again after Stop.
    svc.desiredRunning = false;
    deployGeneration[svc.id] = (deployGeneration[svc.id] ?? 0) + 1;
    svc.restartAttempts = 0;
    svc.nextRestartAt = 0;
    healthFailures.remove(svc.id);
    memoryStrikes.remove(svc.id);
    healthySince.remove(svc.id);
    await stopExposure(svc);
    await engine.invokeMethod('stop', {'id': svc.id, 'name': svc.name, 'port': svc.port, 'cancelDeploy': true});
    running[svc.id] = false;
    for (final d in deployments.where((d) => d.svcId == svc.id && d.status == 'Active')) { d.status = 'Removed'; }
    log('Stopped ${svc.name}');
    await save();
  }
}

final store = Store();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  const MethodChannel('railhost/import_progress')
      .setMethodCallHandler((call) async {
    if (call.method == 'progress' && call.arguments is Map) {
      store.updateImport(Map<dynamic, dynamic>.from(call.arguments as Map));
    }
  });
  runApp(const RailHostApp());
  // Load after first frame so a config migration can show its
  // Preparing-data screen; no migration means no loading screen.
  store.load();
}

// Headless entrypoint run by HostService (foreground service) after
// boot, after the APK process is killed/crashes (START_STICKY), and
// while the UI is closed. It loads the same saved state, restores
// desired-running services, then supervises limits/health/restart
// policy on a slow timer. No UI is built here.
@pragma('vm:entry-point')
Future<void> railhostBackground() async {
  WidgetsFlutterBinding.ensureInitialized();
  store.backgroundMode = true;
  await store.load();
  await store.restoreDesiredServices();
  Timer.periodic(const Duration(seconds: 15), (_) async {
    await store.refreshInfo();
  });
}

class RailHostApp extends StatelessWidget {
  const RailHostApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'RailHost', debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(useMaterial3: true).copyWith(
          scaffoldBackgroundColor: bg,
          colorScheme: const ColorScheme.dark(primary: signal,
              onPrimary: Color(0xFF171207), secondary: blue, surface: panel,
              onSurface: Color(0xFFF2EEE6)),
          dividerTheme: const DividerThemeData(color: line, thickness: 1),
          dialogTheme: DialogThemeData(backgroundColor: card,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6),
                  side: const BorderSide(color: line))),
          bottomSheetTheme: const BottomSheetThemeData(backgroundColor: panel,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
                  side: BorderSide(color: line))),
          inputDecorationTheme: InputDecorationTheme(
            filled: true, fillColor: panel,
            // Label always sits on the border, never over the text above
            // the field (Settings labels overlapped the description).
            floatingLabelBehavior: FloatingLabelBehavior.always,
            contentPadding: const EdgeInsets.fromLTRB(12, 18, 12, 12),
            labelStyle: const TextStyle(color: muted, fontSize: 13),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(4),
                borderSide: const BorderSide(color: line)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(4),
                borderSide: const BorderSide(color: line)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(4),
                borderSide: const BorderSide(color: signal, width: 1.5)),
          ),
        ),
        home: const Shell(),
      );
}

IconData kindIcon(String kind) => switch (kind) {
      'Database' => Icons.storage, 'PHP' || 'WordPress' => Icons.language,
      'Node.js' => Icons.code, 'Python' => Icons.terminal,
      'Go' => Icons.bolt, _ => Icons.dns,
    };
String fmtBytes(num b) => b >= 1e9 ? '${(b / 1e9).toStringAsFixed(1)} GB'
    : b >= 1e6 ? '${(b / 1e6).toStringAsFixed(0)} MB' : '$b B';
String ago(int at) {
  final s = (DateTime.now().millisecondsSinceEpoch - at) ~/ 1000;
  if (s < 60) return 'just now';
  if (s < 3600) return '${s ~/ 60}m ago';
  if (s < 86400) return '${s ~/ 3600}h ago';
  return '${s ~/ 86400}d ago';
}

class RailCard extends StatelessWidget {
  final Widget child; final VoidCallback? onTap; final Color? borderColor; final Color? color;
  const RailCard({super.key, required this.child, this.onTap, this.borderColor, this.color});
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        // Square card with a signal edge on the left, like a trackside sign.
        // No radius here: Flutter forbids radius with a non-uniform
        // border, and a square sign is the identity anyway.
        decoration: BoxDecoration(color: color ?? card,
            border: Border(
              left: BorderSide(color: borderColor ?? signal, width: 3),
              top: BorderSide(color: borderColor ?? line),
              right: BorderSide(color: borderColor ?? line),
              bottom: BorderSide(color: borderColor ?? line))),
        child: InkWell(onTap: onTap,
            child: Padding(padding: const EdgeInsets.all(14), child: child)),
      );
}
class SignalButton extends StatelessWidget {
  final String text; final IconData? icon; final VoidCallback? onTap;
  const SignalButton(this.text, {super.key, this.icon, this.onTap});
  @override
  Widget build(BuildContext context) => FilledButton.icon(
        onPressed: onTap, icon: icon == null ? const SizedBox.shrink() : Icon(icon, size: 16),
        label: Text(text, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        style: FilledButton.styleFrom(backgroundColor: signal,
            minimumSize: const Size(48, 48),
            foregroundColor: const Color(0xFF171207),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4))));
}
class GhostButton extends StatelessWidget {
  final String text; final VoidCallback? onTap; final Color? color;
  const GhostButton(this.text, {super.key, this.onTap, this.color});
  @override
  Widget build(BuildContext context) => OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
            minimumSize: const Size(48, 48),
            side: BorderSide(color: color ?? line),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4))),
        child: Text(text, style: TextStyle(color: color ?? const Color(0xFFF2EEE6), fontSize: 13)));
}
class StatusDot extends StatelessWidget {
  final bool on; final String? label;
  const StatusDot(this.on, {super.key, this.label});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        // Signal lamp: lit square when running, hollow when stopped.
        Container(width: 9, height: 9, decoration: BoxDecoration(
            color: on ? green : Colors.transparent,
            borderRadius: BorderRadius.circular(2),
            border: Border.all(color: on ? green : muted))),
        const SizedBox(width: 6),
        Text(label ?? (on ? 'Online' : 'Stopped'),
            style: TextStyle(color: on ? green : muted, fontSize: 11,
                fontFamily: 'monospace', letterSpacing: 0.4)),
      ]);
}

/// RailHost mark: a small solid bullet train, no windows, no speed
/// lines, over one straight rail stripe. Black and white only; white
/// on the dark UI. Same path as assets/logo/*.svg (108 box).
class RailMark extends StatelessWidget {
  final double size;
  final Color color;
  const RailMark({super.key, this.size = 28, this.color = Colors.white});
  @override
  Widget build(BuildContext context) => SizedBox(
      width: size * 1.7, height: size,
      child: CustomPaint(painter: _RailMarkPainter(color)));
}
class _RailMarkPainter extends CustomPainter {
  final Color color;
  const _RailMarkPainter(this.color);
  @override void paint(Canvas canvas, Size size) {
    // Fit the 108 box into the widget, centred.
    final k = size.height / 108;
    canvas.translate((size.width - 108 * k) / 2, 0);
    canvas.scale(k);
    final fill = Paint()..color = color;
    final train = Path()
      ..moveTo(27, 43)
      ..lineTo(53, 43)
      ..cubicTo(63, 43, 73, 51, 81.5, 59.5)
      ..cubicTo(84, 62, 82.5, 66, 78.5, 66)
      ..lineTo(34, 66)
      ..cubicTo(29.8, 66, 27, 63.2, 27, 59)
      ..close();
    canvas.drawPath(train, fill);
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            const Rect.fromLTWH(23, 72, 62, 4.5), const Radius.circular(2.25)),
        fill);
  }
  @override bool shouldRepaint(covariant _RailMarkPainter old) =>
      old.color != color;
}

/// Loading screen: the train mark and name while saved state reads.
/// Shown briefly on every open; a config migration replaces it with
/// the Preparing-data screen below.
class LoadingScreen extends StatelessWidget {
  const LoadingScreen({super.key});
  @override
  Widget build(BuildContext context) => const Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            RailMark(size: 72),
            SizedBox(height: 16),
            Text('RailHost',
                style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.5)),
          ]),
        ),
      );
}

/// Shown only while an update migrates saved configuration.
class MigrationScreen extends StatelessWidget {
  const MigrationScreen({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const RailMark(size: 72),
                const SizedBox(height: 18),
                const Text('RailHost',
                    style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.5)),
                const SizedBox(height: 10),
                Text(
                    store.tr('Preparing data…', 'Menyiapkan data…'),
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Text(
                    store.migrationStep.isEmpty
                        ? store.tr('Initializing…', 'Menginisialisasi…')
                        : store.migrationStep,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: muted, fontSize: 13)),
                const SizedBox(height: 18),
                LinearProgressIndicator(
                  value: store.migrationProgress > 0
                      ? store.migrationProgress
                      : null,
                  color: signal,
                  backgroundColor: line,
                ),
                const SizedBox(height: 10),
                Text(
                    store.tr(
                        'Updating your saved configuration. '
                            'Projects and data stay on this phone.',
                        'Memperbarui konfigurasi tersimpan. '
                            'Proyek dan data tetap di HP ini.'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: muted, fontSize: 12)),
              ]),
            ),
          ),
        ),
      );
}

/// Import/upload progress banner. Rendered by the Shell above every
/// page, so it survives navigation; Cancel asks Kotlin to stop the
/// copy, and a failure stays visible until dismissed.
class ImportProgressBanner extends StatelessWidget {
  const ImportProgressBanner({super.key});
  @override
  Widget build(BuildContext context) {
    if (!store.importRunning && store.importError.isEmpty) {
      return const SizedBox.shrink();
    }
    final failed = !store.importRunning && store.importError.isNotEmpty;
    final pct = (store.importPercent * 100).round();
    final files = store.importFilesTotal > 0
        ? '${store.importFilesDone}/${store.importFilesTotal} files'
        : '${store.importFilesDone} files';
    final size = store.importBytesTotal > 0
        ? '${fmtBytes(store.importBytesDone)} / ${fmtBytes(store.importBytesTotal)}'
        : fmtBytes(store.importBytesDone);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: card,
          border: Border(left: BorderSide(
              color: failed ? red : signal, width: 3),
            top: const BorderSide(color: line),
            right: const BorderSide(color: line),
            bottom: const BorderSide(color: line))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(failed ? Icons.error_outline : Icons.upload_file,
              size: 16, color: failed ? red : signal),
          const SizedBox(width: 8),
          Expanded(child: Text(
              failed ? store.importError
                  : '${store.importLabel} — ${store.importStage}',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600,
                  color: failed ? red : null))),
          if (store.importRunning)
            Text('$pct%', style: const TextStyle(
                fontFamily: 'monospace', fontSize: 13)),
          if (failed)
            IconButton(icon: const Icon(Icons.close, size: 16),
                onPressed: store.dismissImport),
        ]),
        if (store.importRunning) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(
              value: store.importPercent > 0 ? store.importPercent : null,
              color: signal, backgroundColor: line),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(child: Text(
                '$files · $size'
                '${store.importCurrent.isEmpty ? '' : ' · ${store.importCurrent}'}',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: muted, fontSize: 12))),
            GhostButton(store.tr('Cancel', 'Batal'),
                onTap: () => store.cancelImport()),
          ]),
        ],
      ]),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override State<Shell> createState() => _ShellState();
}
class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int page = 0; // 0 Projects 1 Packages 2 Canvas 3 Volumes 4 Terminal 5 Observability 6 Usage 7 Settings
  final visited = <int>{0}; // pages stay mounted once visited (terminal PTY survives)
  Timer? timer;
  @override void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    store.addListener(_rebuild);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      while (store.initializing) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      try { await engine.invokeMethod('requestPermissions'); } catch (_) {}
      await store.refreshInfo();
      if (mounted) setState(() {});
    });
    timer = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (store.initializing) return;
      await store.refreshInfo(); if (mounted) setState(() {});
    });
  }
  void _rebuild() { if (mounted) setState(() {}); }
  @override void didChangeAppLifecycleState(AppLifecycleState state) {
    // Background engine supervises while the UI is not resumed.
    store.uiResumed = state == AppLifecycleState.resumed;
    if (store.uiResumed) { store.reloadStateIfNewer().then((_) => store.refreshInfo()); }
  }
  @override void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel(); store.removeListener(_rebuild); super.dispose();
  }
  void go(int p) => setState(() { page = p; visited.add(p); });
  @override
  Widget build(BuildContext context) {
    if (store.migrating) return const MigrationScreen();
    if (store.initializing) {
      // Brief loading screen (train mark + name) while saved state
      // reads; a migration shows Preparing data instead.
      return const LoadingScreen();
    }
    final pages = [
      ProjectsPage(open: () => go(2), newService: () => showNewService(context)),
      PackagesPage(done: () => go(2)),
      CanvasPage(newService: () => showNewService(context), go: go),
      const VolumesPage(),
      TerminalPage(go: go),
      const ObservabilityPage(),
      const UsagePage(),
      const SettingsPage(),
    ];
    if (!store.installed || !store.baseReady) {
      // Ubuntu plus base packages (fish, curl, nano, git) are the core
      // engine: the setup screen comes before the dashboard until both
      // are ready. Existing installs heal here without re-download.
      return Scaffold(body: SafeArea(child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(height: 24),
          const Row(children: [RailMark(size: 34), SizedBox(width: 10),
            Text('RailHost', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700, letterSpacing: -0.5))]),
          Text(store.tr('Ubuntu is the core engine of RailHost. Install it first; '
              'projects, packages and databases run inside it.',
              'Ubuntu adalah mesin inti RailHost. Pasang dulu; proyek, paket, '
              'dan database berjalan di dalamnya.'),
              style: const TextStyle(color: muted, fontSize: 14)),
          const SizedBox(height: 16),
          const SetupCard(),
        ]))));
    }
    // IndexedStack keeps visited pages mounted, so the terminal PTY session,
    // its scrollback and any running command survive switching pages.
    final stack = IndexedStack(index: page, children: [
      for (var i = 0; i < pages.length; i++)
        if (!visited.contains(i)) const SizedBox.shrink()
        else if (i == 4) pages[i]
        else Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: pages[i]),
    ]);
    if (page == 4) {
      // Terminal fills the whole screen like Termux: no top bar, no bottom
      // nav, no side padding. Navigation lives in the shortcut bar menu.
      return Scaffold(body: SafeArea(child: Column(children: [
        const ImportProgressBanner(), Expanded(child: stack)])));
    }
    return Scaffold(
      body: SafeArea(child: Column(children: [
        _topBar(context),
        const Divider(color: line, height: 1),
        const ImportProgressBanner(),
        Expanded(child: stack),
        _bottomNav(),
      ])),
    );
  }
  Widget _topBar(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(children: [
          const RailMark(),
          const SizedBox(width: 10),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('RailHost', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, letterSpacing: 0.2)),
            Text(store.tr('This phone · ${store.environment}', 'HP ini · ${store.environment}'),
                style: const TextStyle(color: muted, fontSize: 10, fontFamily: 'monospace')),
          ]),
          const Spacer(),
          IconButton(onPressed: () => showPalette(context, go),
              icon: const Icon(Icons.search, color: muted)),
        ]),
      );
  Widget _bottomNav() {
    const items = pageIcons;
    return Container(
      decoration: const BoxDecoration(color: panel,
          border: Border(top: BorderSide(color: line))),
      child: Row(children: [
        for (var i = 0; i < items.length; i++)
          Expanded(child: Semantics(
            button: true,
            selected: page == i,
            label: pageNames[i],
            child: InkWell(onTap: () => go(i),
              child: Container(
                constraints: const BoxConstraints(minHeight: 56),
                padding: const EdgeInsets.only(top: 7, bottom: 6),
                decoration: BoxDecoration(border: Border(top: BorderSide(
                    color: page == i ? signal : Colors.transparent,
                    width: 3))),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(items[i], size: 21,
                      color: page == i ? signal : muted),
                  Text(pageNames[i],
                      style: TextStyle(fontSize: 9,
                          color: page == i ? signal : muted),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ]))))),
      ]),
    );
  }
}

class DottedCanvas extends StatelessWidget {
  final Widget child;
  const DottedCanvas({super.key, required this.child});
  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(color: const Color(0xFF12110E),
            borderRadius: BorderRadius.circular(6)),
        child: CustomPaint(painter: _Dots(), child: child));
}
class _Dots extends CustomPainter {
  @override void paint(Canvas canvas, Size size) {
    // Track bed: paired horizontal rails with sleepers, faint.
    final p = Paint()..color = const Color(0xFF24221B)..strokeWidth = 1;
    for (double y = 18; y < size.height; y += 36) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
      canvas.drawLine(Offset(0, y + 5), Offset(size.width, y + 5), p);
      for (double x = 10; x < size.width; x += 28) {
        canvas.drawLine(Offset(x, y - 3), Offset(x, y + 8), p);
      }
    }
  }
  @override bool shouldRepaint(covariant CustomPainter old) => false;
}

class SetupCard extends StatefulWidget {
  const SetupCard({super.key});
  @override State<SetupCard> createState() => _SetupCardState();
}
class _SetupCardState extends State<SetupCard> {
  String status = ''; bool busy = false;
  @override
  Widget build(BuildContext context) => RailCard(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Set up Ubuntu on this phone', style: TextStyle(fontWeight: FontWeight.w600)),
          Text(store.installed
              ? 'Ubuntu is installed, but base packages (fish, curl, nano, git) are missing. Install them once; Ubuntu is not downloaded again.'
              : 'RailHost runs Ubuntu 24.04 ARM64 via PRoot, no root. One download, about 30 MB, checksum verified, then base packages (fish, curl, nano, git) install automatically.',
              style: const TextStyle(color: muted, fontSize: 13)),
          Text('${store.info['proot'] ?? ''}', style: const TextStyle(color: muted, fontSize: 12, fontFamily: 'monospace')),
          if (status.isNotEmpty) Text(status, style: const TextStyle(color: blue, fontSize: 13)),
          const SizedBox(height: 8),
          SignalButton(busy ? 'Installing…' : store.installed ? 'Install base packages' : 'Install Ubuntu', icon: Icons.download, onTap: busy ? null : () async {
            setState(() { busy = true; status = store.installed
                ? 'Installing base packages (fish, curl, nano, git)…'
                : 'Downloading Ubuntu (about 30 MB), then base packages…'; });
            try {
              await engine.invokeMethod(store.installed ? 'installBase' : 'install');
              await store.refreshInfo();
              status = 'Ubuntu ready with fish, curl, nano and git. Create a service to deploy.';
            } catch (e) { status = 'Failed: $e'; }
            if (mounted) setState(() => busy = false);
            store.save();
          }),
        ]));
}

// Clickable LAN address. Web services open in the browser; databases
// have no web page, so tapping copies their LAN connection URL instead
// of opening a browser tab that would only error.
class ServiceLink extends StatelessWidget {
  final Svc svc; final double fontSize;
  const ServiceLink({super.key, required this.svc, this.fontSize = 12});
  @override
  Widget build(BuildContext context) {
    if (svc.port <= 0) {
      return Text(svc.isDatabase
          ? '${svc.engineLabel} · /root/data/${svc.name}/${svc.dbName}.db'
          : svc.kind,
          style: TextStyle(color: muted, fontSize: fontSize, fontFamily: 'monospace'),
          maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    final label = svc.isDatabase
        ? '${svc.engineLabel} · 127.0.0.1:${svc.port}/${svc.dbName}'
        : '${store.lanIp}:${store.proxyPort(svc) > 0 ? store.proxyPort(svc) : svc.port}';
    return InkWell(
      onTap: () async {
        if (svc.isDatabase) {
          await Clipboard.setData(
              ClipboardData(text: store.dbUrl(svc)));
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text('Database URL copied')));
          }
        } else {
          try {
            await engine.invokeMethod('openUrl', {'url': store.serviceUrl(svc)});
          } catch (_) {
            await Clipboard.setData(ClipboardData(text: store.serviceUrl(svc)));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Could not open browser; address copied')));
            }
          }
        }
      },
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(child: Text(label,
            style: TextStyle(color: blue, fontSize: fontSize,
                fontFamily: 'monospace', decoration: TextDecoration.underline,
                decorationColor: blue),
            maxLines: 1, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 4),
        Icon(svc.isDatabase ? Icons.content_copy : Icons.open_in_new,
            color: blue, size: fontSize + 2),
      ]),
    );
  }
}

class ProjectsPage extends StatefulWidget {
  final VoidCallback open, newService;
  const ProjectsPage({super.key, required this.open, required this.newService});
  @override State<ProjectsPage> createState() => _ProjectsPageState();
}
class _ProjectsPageState extends State<ProjectsPage> {
  String query = '';
  String get sort => store.projectsSort;
  bool get grid => store.projectsGrid;
  Widget projectCard(Project project, {required bool compact}) {
          final svcs = store.servicesOf(project);
          final pOnline =
              svcs.where((x) => store.running[x.id] == true).length;
          return RailCard(
              onTap: () { store.selectProject(project); widget.open(); },
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
            SizedBox(height: compact ? 64 : 110, child: DottedCanvas(child: Center(
              child: svcs.isEmpty
                  ? const Text('No services', style: TextStyle(color: muted, fontSize: 12))
                  : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      for (final s in svcs.take(4))
                        Padding(padding: const EdgeInsets.symmetric(horizontal: 5),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Container(width: 38, height: 38,
                                decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: line)),
                                child: Icon(kindIcon(s.kind), color: signal, size: 19)),
                            Text(s.name, style: const TextStyle(color: muted, fontSize: 10),
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                          ])),
                    ])))),
            const SizedBox(height: 12),
            Row(children: [
              Flexible(child: Text(project.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16), maxLines: 1, overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 6),
              InkWell(onTap: () {
                  project.favorite = !project.favorite; store.save();
                  setState(() {});
                },
                  child: Icon(project.favorite ? Icons.star : Icons.star_border,
                      color: project.favorite ? amber : muted, size: 17)),
              if (project.id == store.activeProject.id) ...[
                const SizedBox(width: 6),
                const Text('active', style: TextStyle(color: green, fontSize: 11)),
              ],
              const Spacer(),
              Text(store.environment, style: const TextStyle(color: muted, fontSize: 12)),
            ]),
            Row(children: [
              Container(width: 7, height: 7, decoration: BoxDecoration(
                  color: pOnline > 0 ? green : muted, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text('$pOnline/${svcs.length} services online',
                  style: const TextStyle(color: muted, fontSize: 12)),
            ]),
            if (!compact) for (final s in svcs)
              Padding(padding: const EdgeInsets.only(top: 6),
                child: Row(children: [
                  Icon(kindIcon(s.kind), color: signal, size: 15),
                  const SizedBox(width: 6),
                  Expanded(child: Text(s.name, style: const TextStyle(fontSize: 12),
                      maxLines: 1, overflow: TextOverflow.ellipsis)),
                  Text(s.displayKind,
                      style: const TextStyle(color: muted, fontSize: 11)),
                  const SizedBox(width: 10),
                  StatusDot(store.running[s.id] == true),
                ])),
          ]));
  }
  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.symmetric(vertical: 16), children: [
      Row(children: [
        Text(store.tr('Projects','Proyek'), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: -0.5)),
        const Spacer(),
        GhostButton(store.tr('New project','Proyek baru'),
            onTap: () async {
              final c = TextEditingController();
              final name = await showDialog<String>(context: context,
                  builder: (ctx) => AlertDialog(
                    backgroundColor: panel,
                    title: Text(store.tr('New project', 'Proyek baru')),
                    content: TextField(controller: c, autofocus: true,
                        decoration: InputDecoration(
                            labelText: store.tr('Project name', 'Nama proyek'))),
                    actions: [
                      GhostButton('Cancel', onTap: () => Navigator.pop(ctx)),
                      SignalButton('Create',
                          onTap: () => Navigator.pop(ctx, c.text)),
                    ]));
              if (name != null) {
                store.createProject(name);
                if (mounted) setState(() {});
                widget.open();
              }
            }),
        const SizedBox(width: 8),
        SignalButton(store.tr('New','Baru'), icon: Icons.add, onTap: widget.newService),
      ]),
      const SizedBox(height: 14),
      TextField(onChanged: (v) => setState(() => query = v),
          decoration: InputDecoration(hintText: store.tr('Search projects', 'Cari proyek'),
              hintStyle: TextStyle(color: muted), prefixIcon: Icon(Icons.search, color: muted))),
      const SizedBox(height: 10),
      Row(children: [
        Text('${store.projects.length} ${store.tr('projects', 'proyek')}', style: const TextStyle(color: muted, fontSize: 13)),
        const Spacer(),
        for (final s in ['Recent', 'Creation', 'Alphabetical'])
          InkWell(onTap: () => setState(() {
                store.projectsSort = s;
                store.save();
              }),
            child: Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                  color: sort == s ? const Color(0xFF2E2A1E) : Colors.transparent,
                  borderRadius: BorderRadius.circular(6)),
              child: Text(s, style: TextStyle(color: sort == s ? Colors.white : muted, fontSize: 12)))),
        IconButton(
            tooltip: grid ? 'List view' : 'Grid view',
            onPressed: () => setState(() {
                  store.projectsGrid = !grid;
                  store.save();
                }),
            icon: Icon(grid ? Icons.view_list : Icons.grid_view, color: muted)),
      ]),
      if (!store.installed) const SetupCard(),
      if (grid)
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 4,
          crossAxisSpacing: 8,
          childAspectRatio: 0.92,
          children: [
            for (final project in store.sortedProjects(sort, query))
              SingleChildScrollView(
                  physics: const NeverScrollableScrollPhysics(),
                  child: projectCard(project, compact: true)),
          ],
        )
      else
        for (final project in store.sortedProjects(sort, query))
          projectCard(project, compact: false),
    ]);
  }
}

class CanvasPage extends StatefulWidget {
  final VoidCallback newService; final void Function(int) go;
  const CanvasPage({super.key, required this.newService, required this.go});
  @override State<CanvasPage> createState() => _CanvasPageState();
}
class _CanvasPageState extends State<CanvasPage> {
  bool listMode = false;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(children: [
          Row(children: [
            Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: line)),
                child: Text('${store.projectName} · ${store.environment}', style: const TextStyle(fontSize: 13))),
            const Spacer(),
            GhostButton('Activity', onTap: () => widget.go(5)),
            const SizedBox(width: 8),
            GhostButton('Settings', onTap: () => showProjectSettings(context)),
          ]),
          const SizedBox(height: 12),
          Expanded(child: Container(
            decoration: BoxDecoration(color: const Color(0xFF12110E),
                borderRadius: BorderRadius.circular(6), border: Border.all(color: line)),
            child: Stack(children: [
              Positioned.fill(child: CustomPaint(painter: _Dots())),
              if (store.projectServices.isEmpty)
                Center(child: Padding(padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(store.tr('No services on this phone yet', 'Belum ada service di HP ini'),
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16), textAlign: TextAlign.center),
                    Text(store.tr('Add a project folder, a database, or an empty service. It runs inside Ubuntu here.',
                        'Tambah folder proyek, database, atau service kosong. Semuanya berjalan di Ubuntu HP ini.'),
                        style: const TextStyle(color: muted, fontSize: 13), textAlign: TextAlign.center),
                    const SizedBox(height: 14),
                    SignalButton('Add service', icon: Icons.add, onTap: widget.newService),
                    const SizedBox(height: 8),
                    GhostButton('Install packages', onTap: () => widget.go(1)),
                  ])))
              else
                ListView(padding: const EdgeInsets.all(14), children: [
                  for (final s in store.projectServices)
                    FractionallySizedBox(widthFactor: listMode ? 1 : 0.86, alignment: Alignment.centerLeft,
                      child: RailCard(onTap: () => showServiceSheet(context, s),
                        child: Row(children: [
                          Container(width: 34, height: 34,
                              decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(4),
                                  border: Border.all(color: line)),
                              child: Icon(kindIcon(s.kind), color: signal, size: 18)),
                          const SizedBox(width: 10),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(s.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                            ServiceLink(svc: s),
                          ])),
                          StatusDot(store.running[s.id] == true),
                        ]))),
                ]),
              Positioned(left: 12, bottom: 12, child: Row(children: [
                InkWell(onTap: () => setState(() => listMode = !listMode),
                  child: Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: line)),
                      child: Text(listMode ? 'Canvas' : 'List',
                          style: const TextStyle(color: muted, fontSize: 12)))),
              ])),
              Positioned(right: 12, top: 12,
                  child: SignalButton(store.tr('Add','Tambah'), icon: Icons.add, onTap: widget.newService)),
            ]),
          )),
          const SizedBox(height: 8),
          Row(children: [
            GhostButton('Observability', onTap: () => widget.go(5)),
            const SizedBox(width: 8),
            GhostButton(store.tr('Project settings','Pengaturan proyek'), onTap: () => showProjectSettings(context)),
          ]),
        ]));
}

class Template {
  final String name, desc, kind, command; final int port;
  // Framework templates carry an id whose scaffold script runs on
  // first deploy (see templateScaffoldScript) plus starter Variables.
  final String id;
  final Map<String, String> vars;
  const Template(this.name, this.desc, this.kind, this.command, this.port,
      {this.id = '', this.vars = const {}});
}
// Database choices in New service: name, engine, description.
const databaseChoices = [
  ('MariaDB', 'mariadb', 'MySQL-compatible server, MYSQL variables set automatically'),
  ('PostgreSQL', 'postgresql', 'PostgreSQL server, PG variables set automatically'),
  ('SQLite', 'sqlite', 'File database in the service volume, DATABASE_URL set'),
  ('Redis', 'redis', 'In-memory cache and queue store, REDIS_URL set'),
];
const frameworkTemplates = [
  Template('Laravel', 'PHP framework, Composer project with SQLite, ready to deploy',
      'PHP', 'php artisan serve --host=0.0.0.0 --port=\$PORT', 8000,
      id: 'laravel', vars: {
        'APP_ENV': 'production', 'APP_DEBUG': 'false',
        'DB_CONNECTION': 'sqlite', 'SESSION_DRIVER': 'file',
        'CACHE_STORE': 'file', 'QUEUE_CONNECTION': 'sync',
        'RAILHOST_AUTO_MIGRATE': '1',
      }),
  Template('Express', 'Node.js API with Express, ready to deploy',
      'Node.js', 'node server.js', 3000,
      id: 'express', vars: {'NODE_ENV': 'production'}),
  Template('Flask', 'Python web app with Flask and Gunicorn',
      'Python', '.venv/bin/gunicorn app:app --bind 0.0.0.0:\$PORT', 8000,
      id: 'flask', vars: {'APP_ENV': 'production'}),
  Template('Django', 'Python framework with SQLite and Gunicorn',
      'Python', '.venv/bin/gunicorn config.wsgi:application --bind 0.0.0.0:\$PORT', 8000,
      id: 'django', vars: {
        'DJANGO_DEBUG': 'false', 'RAILHOST_AUTO_MIGRATE': '1',
      }),
  Template('FastAPI', 'Python API with FastAPI and Uvicorn, docs at /docs',
      'Python', '.venv/bin/uvicorn main:app --host 0.0.0.0 --port \$PORT', 8000,
      id: 'fastapi', vars: {'APP_ENV': 'production'}),
  Template('Next.js', 'React framework, production build on first deploy',
      'Node.js', 'npm run start -- -H 0.0.0.0 -p \$PORT', 3000,
      id: 'nextjs', vars: {'NODE_ENV': 'production'}),
];
const templates = [
  Template('Static Website', 'HTML/CSS/JS served from /root/apps', 'Static', 'python3 -m http.server \$PORT --bind 0.0.0.0', 8080),
  Template('PHP Website', 'PHP built-in server, php-cli installs automatically on first deploy', 'PHP', 'php -S 0.0.0.0:\$PORT', 8080),
  Template('Node.js App', 'Node HTTP server', 'Node.js', 'node server.js', 3000),
  Template('Python App', 'Python HTTP server', 'Python', 'python3 -m http.server \$PORT --bind 0.0.0.0', 8000),
  ...frameworkTemplates,
  Template('WordPress + MariaDB', 'Guided: install in Console, then deploy', 'WordPress', 'php -S 0.0.0.0:\$PORT', 8080),
  Template('SQLite Database', 'SQLite file database with Database tab and DATABASE_URL', 'Database', '', 0),
  Template('PostgreSQL', 'PostgreSQL service with auto-set PG variables and table browser', 'Database', '', 5432),
  Template('MariaDB', 'MariaDB service with auto-set MYSQL variables and table browser', 'Database', '', 3306),
  Template('Redis', 'Redis cache service with auto-set REDIS variables', 'Database', '', 6379),
];
Svc? addFromTemplate(Template t) {
  if (t.kind == 'Database') {
    final engine = t.name.toLowerCase().contains('postgres') ? 'postgresql'
        : t.name.toLowerCase().contains('sqlite') ? 'sqlite'
        : t.name.toLowerCase().contains('redis') ? 'redis' : 'mariadb';
    return store.createDatabase(engine);
  }
  var base = t.id.isNotEmpty ? t.id
      : t.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-|-$'), '');
  var name = base; var i = 2;
  while (store.services.any((s) => s.name == name)) { name = '$base-${i++}'; }
  final vars = {...t.vars};
  // Per-service secrets for frameworks that need one from the start.
  if (t.id == 'django') vars['DJANGO_SECRET_KEY'] = randomDbPassword() + randomDbPassword();
  if (t.id == 'flask') vars['SECRET_KEY'] = randomDbPassword() + randomDbPassword();
  final svc = Svc('s${DateTime.now().millisecondsSinceEpoch}', name, t.kind,
      store.randomFreePort(), t.command,
      projectId: store.activeProject.id, template: t.id,
      vars: vars, appliedVars: Map.from(vars));
  store.services.add(svc);
  store.ensureProxyPort(svc);
  store.log('Created $name from template ${t.name}');
  store.save();
  return svc;
}
// Scaffold for a framework template, run inside Ubuntu on first
// deploy with its output in the deployment log. Idempotent: the
// .railhost-template marker means later deploys skip it, and a
// failed first attempt can simply be deployed again.
String templateScaffoldScript(String templateId, String serviceName) {
  final body = switch (templateId) {
    'laravel' => r'''
if [ ! -f artisan ]; then
  echo "Creating Laravel project with Composer (first deploy can take a few minutes)..."
  # Fresh Ubuntu Base has neither curl nor Composer: the scaffold
  # used to die here with "curl: not found" / "composer: not found"
  # (proven in Redroid, run 50973355076). Install prerequisites
  # first, the same way deploy installs the PHP runtime itself.
  if ! command -v curl >/dev/null 2>&1 || ! command -v unzip >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
    echo "Installing Laravel prerequisites (curl, ca-certificates, unzip, git)..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get -o APT::Sandbox::User=root update && apt-get -o APT::Sandbox::User=root install -y --no-install-recommends curl ca-certificates unzip git
  fi
  command -v composer >/dev/null 2>&1 || { echo "Installing Composer..."; curl -fsSL -o /usr/local/bin/composer https://getcomposer.org/composer-stable.phar && chmod +x /usr/local/bin/composer; }
  rm -rf /root/apps/.railhost-laravel-tmp
  composer create-project --no-interaction --prefer-dist laravel/laravel /root/apps/.railhost-laravel-tmp
  cp -a /root/apps/.railhost-laravel-tmp/. ./
  rm -rf /root/apps/.railhost-laravel-tmp
fi
[ -f .env ] || cp .env.example .env
grep -q '^APP_KEY=base64:' .env || php artisan key:generate --force
sed -i 's/^DB_CONNECTION=.*/DB_CONNECTION=sqlite/; s/^SESSION_DRIVER=.*/SESSION_DRIVER=file/; s/^CACHE_STORE=.*/CACHE_STORE=file/; s/^QUEUE_CONNECTION=.*/QUEUE_CONNECTION=sync/' .env
mkdir -p database storage/framework/sessions storage/framework/views storage/framework/cache bootstrap/cache
touch database/database.sqlite
php artisan migrate --force
echo "Laravel scaffold ready."
''',
    'express' => r'''
cat > package.json <<'JSON'
{"name":"express-app","version":"1.0.0","private":true,"scripts":{"start":"node server.js"},"dependencies":{"express":"^4.21.2"}}
JSON
cat > server.js <<'JS'
const express = require('express');
const app = express();
app.get('/', (req, res) => res.json({ app: 'Express on RailHost', status: 'ok' }));
app.listen(process.env.PORT || 3000, '0.0.0.0');
JS
echo "Express scaffold ready."
''',
    'flask' => r'''
cat > requirements.txt <<'REQ'
Flask>=3.1,<4
gunicorn>=23,<24
REQ
cat > app.py <<'PY'
import os
from flask import Flask, jsonify

app = Flask(__name__)
app.config["SECRET_KEY"] = os.environ.get("SECRET_KEY", "change-me")

@app.get("/")
def index():
    return jsonify(app="Flask on RailHost", status="ok")

if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.environ.get("PORT", "8000")))
PY
echo "Flask scaffold ready."
''',
    'django' => r'''
cat > requirements.txt <<'REQ'
Django>=5.1,<6
gunicorn>=23,<24
REQ
if [ ! -f manage.py ]; then
  echo "Installing Django and creating the project..."
  [ -x .venv/bin/python ] || python3 -m venv .venv
  .venv/bin/pip install -r requirements.txt
  .venv/bin/django-admin startproject config .
  cat >> config/settings.py <<'PY'

import os
SECRET_KEY = os.environ.get("DJANGO_SECRET_KEY", SECRET_KEY)
DEBUG = os.environ.get("DJANGO_DEBUG", "false").lower() == "true"
ALLOWED_HOSTS = ["*"]
STATIC_ROOT = BASE_DIR / "staticfiles"
PY
  cat > config/urls.py <<'PY'
from django.contrib import admin
from django.http import JsonResponse
from django.urls import path

def index(request):
    return JsonResponse({"app": "Django on RailHost", "status": "ok"})

urlpatterns = [path("", index), path("admin/", admin.site.urls)]
PY
fi
[ -x .venv/bin/python ] || python3 -m venv .venv
.venv/bin/python manage.py migrate --noinput
echo "Django scaffold ready."
''',
    'fastapi' => r'''
cat > requirements.txt <<'REQ'
fastapi>=0.115,<1
uvicorn[standard]>=0.32,<1
REQ
cat > main.py <<'PY'
from fastapi import FastAPI

app = FastAPI(title="FastAPI on RailHost")

@app.get("/")
def index():
    return {"app": "FastAPI on RailHost", "status": "ok"}
PY
echo "FastAPI scaffold ready."
''',
    'nextjs' => r'''
mkdir -p app
cat > package.json <<'JSON'
{"name":"nextjs-app","version":"1.0.0","private":true,"scripts":{"dev":"next dev","build":"next build","start":"next start"},"dependencies":{"next":"^15.3.0","react":"^19.1.0","react-dom":"^19.1.0"}}
JSON
cat > next.config.mjs <<'JS'
/** @type {import('next').NextConfig} */
export default {};
JS
cat > app/layout.js <<'JS'
export const metadata = { title: 'Next.js on RailHost' };
export default function RootLayout({ children }) {
  return <html lang="en"><body>{children}</body></html>;
}
JS
cat > app/page.js <<'JS'
export default function Page() {
  return <main><h1>Next.js on RailHost</h1><p>Status: ok</p></main>;
}
JS
echo "Next.js scaffold ready."
''',
    _ => '',
  };
  if (body.isEmpty) return '';
  return 'set -e; mkdir -p /root/apps/$serviceName; cd /root/apps/$serviceName; '
      'if [ -f .railhost-template ]; then echo "Template scaffold already created."; exit 0; fi; '
      'echo "Creating $templateId template in /root/apps/$serviceName..."\n'
      '$body\n'
      'printf %s ${shellQuote(templateId)} > .railhost-template; '
      'echo "Template $templateId created. Installing dependencies and deploying..."';
}
String aptDo(String pkgs) =>
    'export DEBIAN_FRONTEND=noninteractive; mkdir -p /tmp /var/tmp; '
    'dpkg --configure -a || true; '
    'apt-get -o APT::Sandbox::User=root update && '
    'apt-get -o APT::Sandbox::User=root install -y --no-install-recommends $pkgs';
String phpScript(String v, {bool ppa = false}) =>
    (ppa
        ? '${aptDo('software-properties-common ca-certificates')} && '
            'add-apt-repository -y ppa:ondrej/php && '
        : '') +
    '${aptDo('php$v-cli php$v-common php$v-mbstring php$v-xml php$v-curl php$v-mysql php$v-sqlite3 php$v-zip php$v-gd php$v-intl')} && '
    'ln -sf /usr/bin/php$v /usr/local/bin/php && php -v | head -1';
String nodeScript(String major) =>
    '${aptDo('ca-certificates curl')} && set -e; cd /tmp; '
    'curl -fsSL -o SHASUMS256.txt https://nodejs.org/dist/latest-v$major.x/SHASUMS256.txt; '
    r"FILE=$(grep 'linux-arm64.tar.gz$' SHASUMS256.txt | awk '{print $2}'); "
    r'curl -fsSL -O https://nodejs.org/dist/latest-v'
    '$major'
    r'.x/$FILE; '
    r'grep " $FILE$" SHASUMS256.txt | sha256sum -c -; '
    // Clean before extracting: tar over an older Node leaves stale
    // files in lib/node_modules/npm and npm dies with "Class extends
    // value undefined is not a constructor or null".
    'rm -rf /usr/local/lib/node_modules/npm '
    '/usr/local/lib/node_modules/corepack /root/.npm/_cacache '
    '/root/.npm/_npx; '
    'rm -f /usr/local/bin/node /usr/local/bin/npm /usr/local/bin/npx '
    '/usr/local/bin/corepack; '
    r'tar -xzf $FILE -C /usr/local --strip-components=1; '
    'hash -r; node --version; npm --version; '
    r'D=$(mktemp -d); cd $D; '
    r'''printf '{"name":"railhost-health","version":"1.0.0"}' > package.json; '''
    'npm install --dry-run --ignore-scripts --no-audit --no-fund; '
    r'cd /; rm -rf $D; echo npm health check passed';
String pythonScript(String v, {bool ppa = false}) =>
    (ppa
        ? '${aptDo('software-properties-common ca-certificates')} && '
            'add-apt-repository -y ppa:deadsnakes/ppa && '
        : '') +
    '${aptDo('python$v python$v-venv')} && '
    'ln -sf /usr/bin/python$v /usr/local/bin/python3 && python3 --version';
String pgScript(String v) => v == '16'
    ? '${aptDo('postgresql-16 postgresql-client-16')} && psql --version'
    : '${aptDo('ca-certificates curl gnupg')} && set -e; '
        'install -d /usr/share/postgresql-common/pgdg; '
        'curl -fsSL -o /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc '
        'https://www.postgresql.org/media/keys/ACCC4CF8.asc; '
        r'echo "deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt noble-pgdg main" > /etc/apt/sources.list.d/pgdg.list; '
        '${aptDo('postgresql-$v postgresql-client-$v')} && psql --version';

class PkgVersion {
  final String label, script;
  const PkgVersion(this.label, [this.script = '']);
}
class Pkg {
  final String name, desc, binary, packages, versionCmd, kind, command;
  // Packages page grouping: Runtime and Database only. Tools such
  // as git/curl/composer/tunnel agents install automatically with
  // Ubuntu or on first use, not as a shopping list.
  final String group;
  final int port;
  final List<PkgVersion> versions;
  const Pkg(this.name, this.desc, this.binary, this.packages, this.versionCmd,
      {this.kind = '', this.command = '', this.port = 0,
      this.group = 'Runtime', this.versions = const []});
  List<PkgVersion> get options =>
      versions.isEmpty ? const [PkgVersion('Ubuntu default')] : versions;
}
final packages = [
  Pkg('PHP', 'php-cli for PHP websites and WordPress', 'php', 'php-cli',
      'php -v | head -1', group: 'Runtime', versions: [
    PkgVersion('8.3 (Ubuntu)', phpScript('8.3')),
    PkgVersion('8.4', phpScript('8.4', ppa: true)),
    PkgVersion('8.2', phpScript('8.2', ppa: true)),
    PkgVersion('8.1', phpScript('8.1', ppa: true)),
  ]),
  Pkg('Node.js', 'Node.js runtime and npm for JavaScript applications', 'node',
      'nodejs npm', 'node --version', group: 'Runtime', versions: [
    PkgVersion('22 LTS', nodeScript('22')),
    PkgVersion('24', nodeScript('24')),
    PkgVersion('20 LTS', nodeScript('20')),
    PkgVersion('18 (apt, old)',
        'rm -rf /usr/local/lib/node_modules/npm '
        '/usr/local/lib/node_modules/corepack /root/.npm/_cacache '
        '/root/.npm/_npx; '
        'rm -f /usr/local/bin/node /usr/local/bin/npm /usr/local/bin/npx '
        '/usr/local/bin/corepack; '
        '${aptDo('nodejs npm')} && node --version'),
  ]),
  Pkg('Python 3', 'Python runtime and pip', 'python3', 'python3 python3-pip',
      'python3 --version', group: 'Runtime', versions: [
    PkgVersion('3.12 (Ubuntu)',
        '${aptDo('python3.12 python3.12-venv python3-pip')} && '
        'ln -sf /usr/bin/python3.12 /usr/local/bin/python3 && python3 --version'),
    PkgVersion('3.13', pythonScript('3.13', ppa: true)),
    PkgVersion('3.11', pythonScript('3.11', ppa: true)),
  ]),
  Pkg('Go', 'Go runtime for compiled web services', 'go', 'golang-go',
      'go version', group: 'Runtime', versions: [
    PkgVersion('Ubuntu default', aptDo('golang-go') + ' && go version'),
  ]),
  Pkg('MariaDB', 'MySQL-compatible database server', 'mariadbd',
      'mariadb-server mariadb-client', 'mariadbd --version',
      kind: 'Database', group: 'Database', port: 3306, versions: [
    PkgVersion('10.11 (Ubuntu)', aptDo('mariadb-server mariadb-client')),
  ]),
  Pkg('PostgreSQL', 'PostgreSQL database server', 'psql', 'postgresql',
      'psql --version', kind: 'Database', group: 'Database', port: 5432, versions: [
    PkgVersion('16 (Ubuntu)', pgScript('16')),
    PkgVersion('17', pgScript('17')),
    PkgVersion('15', pgScript('15')),
  ]),
  Pkg('SQLite', 'SQLite command line and file databases', 'sqlite3', 'sqlite3',
      'sqlite3 --version', kind: 'Database', group: 'Database', port: 0),
  Pkg('Redis', 'In-memory cache and queue store', 'redis-server', 'redis-server',
      'redis-server --version', kind: 'Database', group: 'Database', port: 6379, versions: [
    PkgVersion('7.0 (Ubuntu)', aptDo('redis-server')),
  ]),
];
// Tunnel agents: installed from service Settings > Networking or
// automatically on first tunnel start. Deliberately not part of
// the Packages page (Runtime + Database only).
final tunnelToolPackages = [
  Pkg('Cloudflared', 'Cloudflare quick tunnel, no login', 'cloudflared',
      'cloudflared', 'cloudflared --version', versions: [
    PkgVersion('Latest', 'curl -fsSL --connect-timeout 15 --max-time 180 '
        '-o /usr/local/bin/cloudflared '
        'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64 '
        '&& chmod +x /usr/local/bin/cloudflared && cloudflared --version'),
  ]),
  Pkg('OpenSSH client', 'ssh client for localhost.run tunnel', 'ssh',
      'openssh-client', 'ssh -V 2>&1'),
  Pkg('ngrok', 'ngrok tunnel agent, needs your own authtoken', 'ngrok',
      'ngrok', 'ngrok version', versions: [
    PkgVersion('Latest',
        'curl -fsSL https://ngrok-agent.s3.amazonaws.com/ngrok.asc | '
        'tee /etc/apt/trusted.gpg.d/ngrok.asc >/dev/null; '
        'echo "deb https://ngrok-agent.s3.amazonaws.com buster main" '
        '> /etc/apt/sources.list.d/ngrok.list; '
        + aptDo('ngrok') + ' && ngrok version'),
  ]),
];
String aptRemove(String pkgs) =>
    'export DEBIAN_FRONTEND=noninteractive; mkdir -p /tmp /var/tmp; '
    'dpkg --configure -a || true; '
    'apt-get -o APT::Sandbox::User=root remove -y $pkgs; '
    'apt-get -o APT::Sandbox::User=root autoremove -y';
// Removal scripts per package. Service data under /root/data is never
// touched. Python is special: Ubuntu's own python3.12 is a system
// dependency (apt itself needs it), so only the extra version and
// the /usr/local symlink are removed; the system Python stays.
String uninstallScript(Pkg pkg) => switch (pkg.name) {
      'PHP' => '${aptRemove("'php8.1-*' 'php8.2-*' 'php8.3-*' 'php8.4-*' php-cli")} ; '
          'rm -f /usr/local/bin/php; hash -r; '
          'command -v php >/dev/null 2>&1 && exit 1 || echo PHP removed',
      'Node.js' => 'rm -rf /usr/local/lib/node_modules/npm '
          '/usr/local/lib/node_modules/corepack; '
          'rm -f /usr/local/bin/node /usr/local/bin/npm /usr/local/bin/npx '
          '/usr/local/bin/corepack; ${aptRemove('nodejs npm')}; hash -r; '
          'command -v node >/dev/null 2>&1 && exit 1 || echo Node.js removed',
      'Python 3' => 'rm -f /usr/local/bin/python3; '
          '${aptRemove('python3.13 python3.13-venv python3.11 python3.11-venv')}; '
          'echo "Extra Python removed; Ubuntu system Python 3.12 stays '
          '(apt needs it): \$(/usr/bin/python3 --version 2>/dev/null)"; '
          'test ! -e /usr/local/bin/python3',
      'MariaDB' => '${aptRemove('mariadb-server mariadb-client mariadb-common')} ; '
          'hash -r; command -v mariadbd >/dev/null 2>&1 && exit 1 '
          '|| echo MariaDB removed, data in /root/data kept',
      'PostgreSQL' => '${aptRemove("'postgresql-15' 'postgresql-16' 'postgresql-17' 'postgresql-client-15' 'postgresql-client-16' 'postgresql-client-17' postgresql postgresql-client")} ; '
          'hash -r; command -v psql >/dev/null 2>&1 && exit 1 '
          '|| echo PostgreSQL removed, data in /root/data kept',
      'Cloudflared' => 'rm -f /usr/local/bin/cloudflared; hash -r; '
          'command -v cloudflared >/dev/null 2>&1 && exit 1 '
          '|| echo Cloudflared removed',
      'ngrok' => '${aptRemove('ngrok')}; rm -f /etc/apt/sources.list.d/ngrok.list; '
          'hash -r; command -v ngrok >/dev/null 2>&1 && exit 1 '
          '|| echo ngrok removed',
      _ => '${aptRemove(pkg.packages)}; hash -r; '
          'command -v ${pkg.binary} >/dev/null 2>&1 && exit 1 '
          '|| echo ${pkg.name} removed',
    };
const packageGroups = ['Runtime', 'Database'];
String packageGroupDesc(String group) => switch (group) {
      'Runtime' => 'Languages that run your project code.',
      'Database' => 'Database servers; Create service makes one you can link.',
      _ => '',
    };
class PackagesPage extends StatefulWidget {
  final VoidCallback done;
  const PackagesPage({super.key, required this.done});
  @override State<PackagesPage> createState() => _PackagesPageState();
}
class _PackagesPageState extends State<PackagesPage> {
  Timer? timer;
  @override void initState() {
    super.initState();
    store.refreshPackages();
    // Poll install log lines while any install runs. Busy/message state
    // itself lives in the Store, so leaving and returning to this page
    // shows the same in-progress install instead of a fresh Install button.
    timer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (store.pkgBusy.isEmpty) return;
      for (final name in store.pkgBusy.toList()) {
        try {
          final lines = List<String>.from(
              await engine.invokeMethod('logs', {'id': 'pkg-$name'}) ?? []);
          store.pkgLogs[name] =
              lines.length <= 3 ? lines.join('\n') : lines.sublist(lines.length - 3).join('\n');
        } catch (_) {}
      }
      if (mounted) setState(() {});
    });
  }
  @override void dispose() { timer?.cancel(); super.dispose(); }
  void createDbService(Pkg pkg) {
    final eng = switch (pkg.name) {
      'MariaDB' => 'mariadb', 'PostgreSQL' => 'postgresql',
      'Redis' => 'redis', _ => 'sqlite',
    };
    final svc = store.createDatabase(eng);
    showServiceSheet(context, svc);
  }
  Future<void> confirmUninstall(Pkg pkg) async {
    final users = store.servicesUsingPackage(pkg);
    final runningUsers =
        users.where((s) => store.running[s.id] == true).toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: panel,
        title: Text('Uninstall ${pkg.name}?'),
        content: Text([
          if (users.isEmpty)
            'No service uses ${pkg.name} right now.'
          else
            'Used by: ${users.map((s) => s.name).join(', ')}. '
                'Those services will fail until it is installed again '
                '(deploy reinstalls it automatically).',
          if (runningUsers.isNotEmpty)
            'Currently Online: ${runningUsers.map((s) => s.name).join(', ')}. '
                'Stop them first if you can.',
          if (pkg.name == 'Python 3')
            'Ubuntu system Python 3.12 stays because apt needs it; '
                'only the extra version is removed.',
          'Service data in /root/data is not deleted.',
        ].join('\n\n')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Uninstall',
                  style: TextStyle(color: red))),
        ],
      ),
    );
    if (ok == true) await store.uninstallPackage(pkg);
    if (mounted) setState(() {});
  }
  Widget pkgCard(Pkg pkg) {
    final installed = (store.pkgStatus[pkg.name] ?? '').isNotEmpty;
    final busy = store.pkgBusy.contains(pkg.name);
    return RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(pkg.kind == 'Database' ? Icons.storage : Icons.inventory_2, color: signal),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(pkg.name, style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(pkg.desc, style: const TextStyle(color: muted, fontSize: 12)),
          Text(installed ? 'Installed · ${store.pkgStatus[pkg.name]}' : 'Not installed',
              style: TextStyle(color: installed ? green : muted, fontSize: 12)),
        ])),
        if (installed && !busy)
          const Icon(Icons.check_circle, color: green, size: 20),
      ]),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(8),
              border: Border.all(color: line)),
          child: DropdownButton<String>(
            value: store.pkgVersion(pkg),
            dropdownColor: panel, underline: const SizedBox.shrink(),
            style: const TextStyle(color: Colors.white, fontSize: 13),
            items: [for (final v in pkg.options)
              DropdownMenuItem(value: v.label, child: Text(v.label))],
            onChanged: busy ? null : (v) {
              if (v == null) return;
              store.pkgVersions[pkg.name] = v;
              store.save();
              setState(() {});
            },
          ),
        ),
        SignalButton(
            busy
                ? (store.pkgRemoving.contains(pkg.name)
                    ? 'Uninstalling…' : 'Installing…')
                : installed ? 'Install this version' : 'Install',
            onTap: busy || !store.installed
                ? null
                : () => store.installPackage(pkg)),
        if (installed && !busy)
          GhostButton('Uninstall', color: red,
              onTap: () => confirmUninstall(pkg)),
        if (pkg.kind == 'Database')
          GhostButton('Create service', onTap: () => createDbService(pkg)),
      ]),
      if (busy) ...[
        const SizedBox(height: 10),
        const LinearProgressIndicator(color: signal, backgroundColor: line),
        if ((store.pkgLogs[pkg.name] ?? '').isNotEmpty)
          Padding(padding: const EdgeInsets.only(top: 6),
              child: Text(store.pkgLogs[pkg.name]!,
                  style: const TextStyle(color: muted, fontSize: 11,
                      fontFamily: 'monospace'),
                  maxLines: 3, overflow: TextOverflow.ellipsis)),
      ],
    ]));
  }
  @override
  Widget build(BuildContext context) => ListView(
      padding: const EdgeInsets.symmetric(vertical: 16), children: [
        Text(store.tr('Packages', 'Paket'),
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: -0.5)),
        const Text('Install tools once into Ubuntu, in the version you choose. '
            'Deploy reuses what is already installed.',
            style: TextStyle(color: muted, fontSize: 13)),
        if (!store.installed) ...[const SizedBox(height: 12), const SetupCard()],
        if (store.pkgMessage.isNotEmpty)
          Padding(padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(store.pkgMessage,
                  style: const TextStyle(color: blue, fontSize: 13))),
        for (final group in packageGroups) ...[
          const SizedBox(height: 14),
          Text(group,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          Text(packageGroupDesc(group),
              style: const TextStyle(color: muted, fontSize: 13)),
          const SizedBox(height: 6),
          for (final pkg in packages.where((p) => p.group == group))
            pkgCard(pkg),
        ],
        const SizedBox(height: 16),
        const Text('Create a service',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const Text('Templates still create services; packages above install the tools they need.',
            style: TextStyle(color: muted, fontSize: 13)),
        const SizedBox(height: 6),
        for (final t in templates)
          RailCard(child: Row(children: [
            Icon(kindIcon(t.kind), color: signal), const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t.name, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(t.desc, style: const TextStyle(color: muted, fontSize: 12)),
            ])),
            SignalButton(t.kind == 'Database' ? 'Create service' : 'Deploy', onTap: () {
              final svc = addFromTemplate(t);
              if (svc == null) return;
              showServiceSheet(context, svc);
              // Framework and database templates deploy right away;
              // scaffold and install progress shows in the log.
              if (svc.isDatabase || svc.template.isNotEmpty) {
                store.deploy(svc, 'Template: ${t.name}');
              }
            }),
          ])),
      ]);
}


// Volumes: one persistent volume per service at /root/data/<service>,
// exposed to the process as RAILHOST_VOLUME_PATH. This is the other
// half of the two folders seen in Terminal:
//   /root/apps/<service>  project code (Explorer edits this)
//   /root/data/<service>  volume: database files, uploads, app data
// Redeploy/restart keeps both; deleting the service deletes both.
class VolumesPage extends StatefulWidget {
  const VolumesPage({super.key});
  @override State<VolumesPage> createState() => _VolumesPageState();
}
class _VolumesPageState extends State<VolumesPage> {
  Map<String, dynamic> info = {};
  bool loading = true;
  bool allProjects = false;
  String status = '';
  @override void initState() { super.initState(); refresh(); }
  List<Svc> get shown =>
      allProjects ? store.services : store.projectServices;
  Future<void> refresh() async {
    if (mounted) setState(() => loading = true);
    try {
      final r = await engine.invokeMethod('volumeInfo',
          {'names': store.services.map((s) => s.name).toList()});
      info = Map<String, dynamic>.from(r ?? {});
    } catch (e) {
      status = 'Could not read volumes: $e';
    }
    if (mounted) setState(() => loading = false);
  }
  Map<String, dynamic> volOf(Svc svc) =>
      Map<String, dynamic>.from(info[svc.name] ?? {});
  Future<void> backup(Svc svc) async {
    // A running database can produce an inconsistent copy; stop it
    // for the export and redeploy afterwards.
    final wasRunning = store.running[svc.id] == true;
    try {
      if (wasRunning) {
        setState(() => status =
            'Stopping ${svc.name} for a consistent volume export…');
        await store.stop(svc);
      }
      final r = await engine.invokeMethod('downloadFile', {
        'service': svc.name, 'path': '', 'root': 'data',
        'fileName': '${svc.name}-volume.zip',
      });
      setState(() => status = r == null
          ? 'Backup cancelled'
          : 'Volume backup downloaded: ${svc.name}-volume.zip');
      if (r != null) store.log('Exported volume of ${svc.name}');
    } catch (e) {
      setState(() => status = 'Export failed: $e');
    } finally {
      if (wasRunning) await store.deploy(svc, 'After volume export');
    }
  }
  Future<void> restore(Svc svc) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) =>
        AlertDialog(backgroundColor: panel,
          title: Text('Restore volume of ${svc.name}?'),
          content: Text('Pick a volume ZIP exported from RailHost. '
              '${svc.name} stops, files in /root/data/${svc.name} are '
              'overwritten, checksums are verified, then it redeploys.'),
          actions: [
            GhostButton('Cancel', onTap: () => Navigator.pop(ctx, false)),
            SignalButton('Pick ZIP and restore',
                onTap: () => Navigator.pop(ctx, true)),
          ]));
    if (ok != true) return;
    final wasRunning = store.running[svc.id] == true;
    try {
      if (wasRunning) await store.stop(svc);
      final r = await engine.invokeMethod('importZip',
          {'service': svc.name, 'root': 'data'});
      setState(() => status = r == null
          ? 'Restore cancelled'
          : 'Volume of ${svc.name} restored and checksum-verified.');
      if (r != null) store.log('Restored volume of ${svc.name}');
    } catch (e) {
      setState(() => status = 'Restore failed: $e');
    } finally {
      if (wasRunning) await store.deploy(svc, 'After volume restore');
      await refresh();
    }
  }
  Future<void> clear(Svc svc) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) =>
        AlertDialog(backgroundColor: panel,
          title: Text('Empty volume of ${svc.name}?'),
          content: Text('This stops ${svc.name} and deletes everything in '
              '/root/data/${svc.name} (database files, uploads, app data). '
              'Project code in /root/apps/${svc.name} stays. '
              'This cannot be undone; export the volume ZIP first.'),
          actions: [
            GhostButton('Cancel', onTap: () => Navigator.pop(ctx, false)),
            SignalButton('Empty volume',
                onTap: () => Navigator.pop(ctx, true)),
          ]));
    if (ok != true) return;
    try {
      await store.stop(svc);
      await engine.invokeMethod('clearVolume', {'name': svc.name});
      store.log('Emptied volume of ${svc.name}');
      setState(() => status =
          'Volume of ${svc.name} emptied. Deploy to start it fresh.');
    } catch (e) {
      setState(() => status = 'Empty volume failed: $e');
    }
    await refresh();
  }
  @override
  Widget build(BuildContext context) {
    final totalBytes = shown.fold<num>(
        0, (a, s) => a + ((volOf(s)['bytes'] as num?) ?? 0));
    final diskTotal = (store.info['diskTotal'] ?? 0) as num;
    final diskAvail = (store.info['diskAvail'] ?? 0) as num;
    return ListView(padding: const EdgeInsets.symmetric(vertical: 16),
        children: [
      Row(children: [
        Text(store.tr('Volumes', 'Volume'),
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700,
                letterSpacing: -0.5)),
        const Spacer(),
        GhostButton(store.tr('Refresh', 'Muat ulang'), onTap: refresh),
      ]),
      Text(store.tr(
          'One persistent volume per service. It survives redeploy and '
          'restart; only deleting the service or emptying it here removes it.',
          'Satu volume persisten per service. Isinya bertahan saat redeploy '
          'dan restart; hanya hapus service atau kosongkan di sini yang menghapusnya.'),
          style: const TextStyle(color: muted, fontSize: 13)),
      const SizedBox(height: 10),
      RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
          children: [
        const Text('Why are there apps and data in Terminal?',
            style: TextStyle(fontWeight: FontWeight.w600)),
        const Text('/root/apps/<service> — project code. Explorer edits '
            'this folder; deploys run from here.\n'
            '/root/data/<service> — the volume. Database files, uploads '
            'and app data live here, exposed as RAILHOST_VOLUME_PATH.\n'
            'Keeping them apart means replacing code never wipes data, '
            'and backing up data never copies node_modules.',
            style: TextStyle(color: muted, fontSize: 13)),
      ])),
      Wrap(spacing: 8, children: [
        for (final all in [false, true])
          InkWell(onTap: () => setState(() => allProjects = all),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                  color: allProjects == all ? signal : card,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: line)),
              child: Text(all
                      ? store.tr('All projects', 'Semua proyek')
                      : '${store.tr('Project', 'Proyek')}: ${store.projectName}',
                  style: TextStyle(
                      color: allProjects == all
                          ? const Color(0xFF171207) : muted,
                      fontSize: 13)))),
      ]),
      const SizedBox(height: 8),
      Text('${shown.length} volumes · ${fmtBytes(totalBytes)} used'
          '${diskTotal > 0 ? ' · phone disk ${fmtBytes(diskTotal - diskAvail)} / ${fmtBytes(diskTotal)}' : ''}',
          style: const TextStyle(color: muted, fontSize: 13)),
      if (status.isNotEmpty)
        Padding(padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(status,
                style: const TextStyle(color: blue, fontSize: 13))),
      if (loading)
        const Padding(padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator(color: signal)))
      else if (shown.isEmpty)
        const RailCard(child: Text(
            'No services yet. Create a service and its volume appears here.',
            style: TextStyle(color: muted, fontSize: 13)))
      else
        for (final svc in shown)
          Builder(builder: (context) {
            final v = volOf(svc);
            final bytes = (v['bytes'] as num?) ?? 0;
            final files = (v['files'] as num?) ?? 0;
            final modified = (v['modified'] as num?) ?? 0;
            final project = store.projects
                .where((p) => p.id == svc.projectId).firstOrNull;
            return RailCard(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.storage, color: signal),
                const SizedBox(width: 10),
                Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${svc.name}-volume',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('${svc.displayKind} · ${project?.name ?? store.projectName}',
                      style: const TextStyle(color: muted, fontSize: 12)),
                ])),
                StatusDot(store.running[svc.id] == true),
              ]),
              const SizedBox(height: 8),
              Text('Mount path: /root/data/${svc.name}',
                  style: const TextStyle(fontSize: 12,
                      fontFamily: 'monospace', color: blue)),
              Text('Code folder: /root/apps/${svc.name}',
                  style: const TextStyle(fontSize: 12,
                      fontFamily: 'monospace', color: muted)),
              Text('RAILHOST_VOLUME_PATH=/root/data/${svc.name}',
                  style: const TextStyle(fontSize: 12,
                      fontFamily: 'monospace', color: muted)),
              const SizedBox(height: 6),
              Text(v['exists'] == true
                      ? '${fmtBytes(bytes)} · $files files'
                          '${modified > 0 ? ' · changed ${ago(modified.toInt())}' : ''}'
                      : 'Not created yet; created on first deploy.',
                  style: const TextStyle(color: muted, fontSize: 13)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                GhostButton('Open service',
                    onTap: () => showServiceSheet(context, svc)),
                GhostButton('Copy mount path', onTap: () async {
                  await Clipboard.setData(
                      ClipboardData(text: '/root/data/${svc.name}'));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text('Mount path copied')));
                  }
                }),
                GhostButton('Export volume ZIP', onTap: () => backup(svc)),
                GhostButton('Restore ZIP', onTap: () => restore(svc)),
                GhostButton('Empty volume', color: red,
                    onTap: () => clear(svc)),
              ]),
            ]));
          }),
    ]);
  }
}

Widget usageRow(String label, String value, double frac) => Column(children: [
      Row(children: [
        Text(label, style: const TextStyle(color: muted, fontSize: 13)), const Spacer(),
        Text(value, style: const TextStyle(fontSize: 13, fontFamily: 'monospace')),
      ]),
      Padding(padding: const EdgeInsets.symmetric(vertical: 6),
          child: LinearProgressIndicator(value: frac.clamp(0, 1), color: signal, backgroundColor: line)),
    ]);

class UsagePage extends StatelessWidget {
  const UsagePage({super.key});
  @override
  Widget build(BuildContext context) {
    final total = (store.info['memTotal'] ?? 0) as num;
    final avail = (store.info['memAvail'] ?? 0) as num;
    final online = store.projectServices.where((s) => store.running[s.id] == true).length;
    return ListView(padding: const EdgeInsets.symmetric(vertical: 16), children: [
      Text(store.tr('Usage','Pemakaian'), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: -0.5)),
      const Text('This phone only. No billing, no credits, nothing leaves the device.',
          style: TextStyle(color: muted, fontSize: 13)),
      const SizedBox(height: 14),
      RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Current usage', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        usageRow('Memory', '${fmtBytes(total - avail)} / ${fmtBytes(total)}',
            total > 0 ? (total - avail) / total : 0),
        usageRow('Services online', '$online / ${store.projectServices.length}',
            store.projectServices.isEmpty ? 0 : online / store.projectServices.length),
        usageRow('Deployments', '${store.deployments.where((d) => store.projectServices.any((s) => s.id == d.svcId)).length}',
            (store.deployments.length / 100).clamp(0, 1).toDouble()),
      ])),
      RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Top services', style: TextStyle(fontWeight: FontWeight.w600)),
        if (store.projectServices.isEmpty)
          const Text('No services yet.', style: TextStyle(color: muted, fontSize: 13)),
        for (final s in [...store.projectServices]..sort((a, b) =>
            (store.proxyBytes(b)[0] + store.proxyBytes(b)[1])
                .compareTo(store.proxyBytes(a)[0] + store.proxyBytes(a)[1])))
          Padding(padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Expanded(child: Text(s.name)),
                Text(fmtBytes(store.proxyBytes(s)[0] + store.proxyBytes(s)[1]),
                    style: const TextStyle(color: muted, fontSize: 12,
                        fontFamily: 'monospace')),
                const SizedBox(width: 8),
                StatusDot(store.running[s.id] == true),
              ])),
      ])),
    ]);
  }
}


class ObservabilityPage extends StatefulWidget {
  const ObservabilityPage({super.key});
  @override State<ObservabilityPage> createState() => _ObservabilityPageState();
}
class _ObservabilityPageState extends State<ObservabilityPage> {
  String query = '', chip = 'Metrics', range = '15m';
  bool paused = false;
  final blocks = <String>{'Phone', 'Usage', 'Deployments', 'Error logs'};
  final cpuHist = <double>[], memHist = <double>[], netHist = <double>[];
  List<num> lastNet = [0, 0];
  DateTime? lastSampleAt;
  Map<String, List<String>> svcLogs = {};
  Timer? timer;
  @override void initState() {
    super.initState();
    _sample(); _loadLogs();
    // Second sample quickly so CPU/network have a delta to show live
    // instead of an empty chart for the first interval.
    Future<void>.delayed(const Duration(seconds: 1), () { if (!paused) _sample(); });
    timer = Timer.periodic(const Duration(seconds: 2), (_) { if (!paused) { _sample(); } });
  }
  @override void dispose() { timer?.cancel(); super.dispose(); }
  Future<void> _sample() async {
    await store.refreshInfo();
    // Native side computes CPU % (Android blocks /proc/stat for apps, so
    // it falls back to RailHost + service process times; cpuSource says
    // which). Network totals come from TrafficStats, also Android-safe.
    cpuHist.add(((store.info['cpuPercent'] ?? 0) as num).toDouble().clamp(0, 100));
    final total = (store.info['memTotal'] ?? 0) as num;
    final avail = (store.info['memAvail'] ?? 0) as num;
    memHist.add(total > 0 ? 100 * (total - avail) / total : 0);
    final net = List<num>.from(store.info['net'] ?? [0, 0]);
    final now = DateTime.now();
    if (lastSampleAt != null) {
      final secs = now.difference(lastSampleAt!).inMilliseconds / 1000;
      if (secs > 0) {
        final bytes = (net[0] - lastNet[0]) + (net[1] - lastNet[1]);
        netHist.add(bytes < 0 ? 0 : bytes / secs / 1024);
      }
    }
    lastNet = net; lastSampleAt = now;
    for (final h in [cpuHist, memHist, netHist]) {
      while (h.length > 120) { h.removeAt(0); }
    }
    if (mounted) setState(() {});
  }
  Future<void> _loadLogs() async {
    for (final svc in store.projectServices) {
      try {
        svcLogs[svc.name] = List<String>.from(
            await engine.invokeMethod('logs', {'id': svc.id}) ?? []);
      } catch (_) { svcLogs[svc.name] = []; }
    }
    if (mounted) setState(() {});
  }
  int get _rangeMs => switch (range) {
        '15m' => 15 * 60 * 1000, '1h' => 3600 * 1000,
        '6h' => 6 * 3600 * 1000, _ => 1 << 62,
      };
  List<double> _hist(List<double> h) {
    final n = switch (range) { '15m' => 30, '1h' => 60, _ => 120 };
    return h.length <= n ? h : h.sublist(h.length - n);
  }
  List<double> _scaled(List<double> data, String unit) {
    final h = _hist(data);
    if (unit == '%') return h;
    final peak = h.fold<double>(1, (m, v) => v > m ? v : m);
    return h.map((v) => v / peak * 100).toList();
  }
  Widget _chart(String title, List<double> data, Color color, String unit) => RailCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const Spacer(),
            Text(data.isEmpty ? '—' : '${data.last.toStringAsFixed(unit == '%' ? 0 : 1)}$unit',
                style: const TextStyle(color: muted, fontSize: 12, fontFamily: 'monospace')),
          ]),
          SizedBox(height: 70, width: double.infinity,
              child: CustomPaint(painter: _Line(_scaled(data, unit), color))),
        ]));
  @override
  Widget build(BuildContext context) {
    final total = (store.info['memTotal'] ?? 0) as num;
    final avail = (store.info['memAvail'] ?? 0) as num;
    final diskTotal = (store.info['diskTotal'] ?? 0) as num;
    final diskAvail = (store.info['diskAvail'] ?? 0) as num;
    final battery = (store.info['battery'] ?? -1) as num;
    final net = List<num>.from(store.info['net'] ?? [0, 0]);
    final online = store.projectServices.where((s) => store.running[s.id] == true).length;
    final cutoff = DateTime.now().millisecondsSinceEpoch - _rangeMs;
    final deps = store.deployments.where((d) => d.at >= cutoff &&
        store.projectServices.any((s) => s.id == d.svcId)).toList();
    final failed = deps.where((d) => d.status == 'Failed').length;
    String svcName(String id) =>
        (store.services.where((s) => s.id == id).map((s) => s.name).toList()..add(id)).first;
    final allLogs = <String>[
      for (final e in svcLogs.entries)
        for (final l in e.value) '${e.key} · $l',
    ];
    final errorLogs = allLogs.where((l) {
      final x = l.toLowerCase();
      return x.contains('error') || x.contains('failed') || x.contains('exception') ||
          x.contains('fatal') || x.contains('denied');
    }).toList();
    final activity = store.activity
        .where((e) => (int.tryParse(e.split('|').first) ?? 0) >= cutoff)
        .map((e) => e.split('|').skip(1).join('|')).toList();
    final rows = switch (chip) {
      'Logs' => allLogs,
      'Error logs' => errorLogs,
      'Deployments' => deps.map((d) =>
          '${svcName(d.svcId)} · ${d.status} · ${d.trigger} · ${ago(d.at)}').toList(),
      'Activity' => activity,
      _ => <String>[],
    }.where((r) => r.toLowerCase().contains(query.toLowerCase())).toList();
    return ListView(padding: const EdgeInsets.symmetric(vertical: 16), children: [
      Row(children: [
        Expanded(child: Text(store.tr('Observability','Observabilitas'),
            style: TextStyle(fontSize: 23, fontWeight: FontWeight.w700, letterSpacing: -0.5))),
        GhostButton(paused ? 'Resume live' : 'Pause live',
            onTap: () => setState(() => paused = !paused)),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: TextField(onChanged: (v) => setState(() => query = v),
            decoration: const InputDecoration(
                hintText: 'Search logs, deployments, activity…',
                hintStyle: TextStyle(color: muted)))),
        const SizedBox(width: 8),
        SignalButton('Run', onTap: () { _sample(); _loadLogs(); }),
      ]),
      SingleChildScrollView(scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(children: [
          for (final r in ['15m', '1h', '6h', 'All'])
            Padding(padding: const EdgeInsets.only(right: 6),
              child: InkWell(onTap: () => setState(() => range = r),
                child: Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                        color: range == r ? const Color(0xFF2E2A1E) : panel,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: line)),
                    child: Text(r, style: TextStyle(
                        color: range == r ? Colors.white : muted, fontSize: 12))))),
          const SizedBox(width: 12),
          for (final c in ['Metrics', 'Logs', 'Error logs', 'Deployments', 'Activity'])
            Padding(padding: const EdgeInsets.only(right: 6),
              child: InkWell(onTap: () => setState(() => chip = c),
                child: Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                        color: chip == c ? signal : panel,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: line)),
                    child: Text(c, style: TextStyle(
                        color: chip == c ? const Color(0xFF171207) : muted, fontSize: 12))))),
        ])),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final b in ['Phone', 'Usage', 'Deployments', 'Error logs'])
          InkWell(onTap: () => setState(() =>
              blocks.contains(b) ? blocks.remove(b) : blocks.add(b)),
            child: Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                    color: blocks.contains(b) ? signal : panel,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: line)),
                child: Text('${blocks.contains(b) ? '✓ ' : '+ '}$b',
                    style: TextStyle(color: blocks.contains(b) ? const Color(0xFF171207) : muted, fontSize: 12)))),
      ]),
      const SizedBox(height: 12),
      if (chip == 'Metrics') ...[
        Text(paused
            ? 'Paused'
            : '● Live · chart shows the last ${_hist(cpuHist).length} samples '
                '(about ${_hist(cpuHist).length * 2} seconds); '
                'the range above filters logs, deployments and activity',
            style: TextStyle(color: paused ? muted : green, fontSize: 12)),
        const SizedBox(height: 6),
        _chart(store.info['cpuSource'] == 'phone'
            ? 'CPU (phone)' : 'CPU (RailHost + services)', cpuHist, blue, '%'),
        _chart('Memory', memHist, signal, '%'),
        _chart('Network KB/s', netHist, green, ' KB/s'),
      ] else
        RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(chip, style: const TextStyle(fontWeight: FontWeight.w600))),
            Text('${rows.length} lines',
                style: const TextStyle(color: muted, fontSize: 12)),
            IconButton(tooltip: 'Copy', visualDensity: VisualDensity.compact,
                onPressed: () => Clipboard.setData(ClipboardData(text: rows.join('\n'))),
                icon: const Icon(Icons.content_copy, color: muted, size: 17)),
          ]),
          if (rows.isEmpty)
            const Text('Nothing matches in this time range.',
                style: TextStyle(color: muted, fontSize: 13)),
          for (final r in rows.take(100))
            Padding(padding: const EdgeInsets.symmetric(vertical: 2),
                child: SelectableText(r, style: TextStyle(
                    color: chip == 'Error logs' ? red : muted,
                    fontSize: 12, fontFamily: 'monospace'))),
        ])),
      if (blocks.contains('Phone'))
        RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('This phone', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          usageRow('Memory', '${fmtBytes(total - avail)} / ${fmtBytes(total)}',
              total > 0 ? (total - avail) / total : 0),
          usageRow('Disk', '${fmtBytes(diskTotal - diskAvail)} / ${fmtBytes(diskTotal)}',
              diskTotal > 0 ? (diskTotal - diskAvail) / diskTotal : 0),
          usageRow('Battery', battery < 0 ? '—' : '${battery.toInt()}%',
              battery < 0 ? 0 : battery / 100),
          Text('Network total ↓ ${fmtBytes(net[0])} · ↑ ${fmtBytes(net[1])} · ${store.lanIp}',
              style: const TextStyle(color: muted, fontSize: 12, fontFamily: 'monospace')),
        ])),
      RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Network per service (proxy traffic)',
            style: TextStyle(fontWeight: FontWeight.w600)),
        const Text('Counted by the local reverse proxy in front of each service. '
            'Direct access to the service port bypasses the proxy and is not counted.',
            style: TextStyle(color: muted, fontSize: 12)),
        const SizedBox(height: 8),
        if (store.projectServices.isEmpty)
          const Text('No services yet.', style: TextStyle(color: muted, fontSize: 13)),
        for (final svc in store.projectServices)
          Padding(padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Expanded(child: Text(svc.name, style: const TextStyle(fontSize: 13))),
                Text('↓ ${fmtBytes(store.proxyBytes(svc)[1])} · ↑ ${fmtBytes(store.proxyBytes(svc)[0])}',
                    style: const TextStyle(color: muted, fontSize: 12, fontFamily: 'monospace')),
              ])),
      ])),
      if (blocks.contains('Usage'))
        RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Project usage', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          usageRow('Services online', '$online / ${store.projectServices.length}',
              store.projectServices.isEmpty ? 0 : online / store.projectServices.length),
          usageRow('Deployments in range', '${deps.length}',
              store.deployments.isEmpty ? 0 : deps.length / store.deployments.length),
          usageRow('Failed in range', '$failed', deps.isEmpty ? 0 : failed / deps.length),
        ])),
      if (blocks.contains('Deployments'))
        RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Recent deployments', style: TextStyle(fontWeight: FontWeight.w600)),
          if (deps.isEmpty)
            const Text('No deployments in this time range.',
                style: TextStyle(color: muted, fontSize: 13)),
          for (final d in deps.take(10))
            Padding(padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Expanded(child: Text('${svcName(d.svcId)} · ${d.trigger}',
                      style: const TextStyle(fontSize: 13))),
                  Text(d.status, style: TextStyle(
                      color: d.status == 'Active' ? green
                          : d.status == 'Failed' ? red : muted,
                      fontSize: 12, fontWeight: FontWeight.w600)),
                  const SizedBox(width: 8),
                  Text(ago(d.at), style: const TextStyle(color: muted, fontSize: 12)),
                ])),
        ])),
      if (blocks.contains('Error logs'))
        RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Error logs', style: TextStyle(fontWeight: FontWeight.w600)),
          if (errorLogs.isEmpty)
            const Text('No errors in service logs.',
                style: TextStyle(color: muted, fontSize: 13)),
          for (final r in errorLogs.take(20))
            Padding(padding: const EdgeInsets.symmetric(vertical: 2),
                child: SelectableText(r, style: const TextStyle(
                    color: red, fontSize: 12, fontFamily: 'monospace'))),
        ])),
    ]);
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override State<SettingsPage> createState() => _SettingsPageState();
}
class _SettingsPageState extends State<SettingsPage> {
  String status = '';
  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.symmetric(vertical: 16), children: [
          Text(store.tr('Settings','Pengaturan'), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: -0.5)),
          const SizedBox(height: 12),
          settingsSection(store.tr('Language', 'Bahasa'), Row(children: [
            for (final (code, label) in [('en', 'English'), ('id', 'Indonesia')])
              Padding(padding: const EdgeInsets.only(right: 8),
                child: InkWell(onTap: () { store.lang = code; store.save(); setState(() {}); },
                  child: Container(padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                      decoration: BoxDecoration(
                          color: store.lang == code ? signal : panel,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: line)),
                      child: Text(label, style: TextStyle(
                          color: store.lang == code ? const Color(0xFF171207) : muted))))),
          ])),
          settingsSection('Ubuntu', Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(store.installed ? 'Ubuntu 24.04 ARM64 installed' : 'Not installed',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            Text('${store.info['proot'] ?? ''}',
                style: const TextStyle(color: muted, fontSize: 12, fontFamily: 'monospace')),
            if (!store.installed) const SetupCard(),
          ])),
          settingsSection(store.tr('Auto-restart', 'Mulai ulang otomatis'),
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(store.info['batteryExempt'] == true
                    ? store.tr(
                        'Battery optimization exemption: ON. Services '
                        'you leave running restart after boot, an APK '
                        'kill/crash, or an update. Services you Stop '
                        'stay stopped.',
                        'Pengecualian optimasi baterai: AKTIF. Service '
                        'yang kamu biarkan berjalan mulai lagi sesudah '
                        'HP restart, APK dibunuh/crash, atau update. '
                        'Service yang kamu Stop tetap berhenti.')
                    : store.tr(
                        'Battery optimization exemption: OFF. Android '
                        'or the phone maker (Xiaomi/HyperOS, Samsung, '
                        'Oppo and others) may kill RailHost in the '
                        'background and block auto-restart after boot.',
                        'Pengecualian optimasi baterai: MATI. Android '
                        'atau pembuat HP (Xiaomi/HyperOS, Samsung, '
                        'Oppo, dan lainnya) bisa membunuh RailHost di '
                        'latar belakang dan memblokir mulai ulang '
                        'otomatis sesudah HP restart.'),
                style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 6),
            Text(store.tr(
                    'For the best chance: allow the exemption below, '
                    'allow autostart for RailHost in the phone '
                    'settings if your phone has that option, and do '
                    'not swipe RailHost away from recent apps. No app '
                    'can guarantee survival against every OEM battery '
                    'manager.',
                    'Supaya peluangnya paling besar: izinkan '
                    'pengecualian di bawah, izinkan autostart untuk '
                    'RailHost di pengaturan HP kalau ada opsinya, dan '
                    'jangan geser RailHost keluar dari aplikasi '
                    'terbaru. Tidak ada aplikasi yang bisa menjamin '
                    'selamat dari semua pengelola baterai OEM.'),
                style: const TextStyle(color: muted, fontSize: 12)),
            const SizedBox(height: 8),
            if (store.info['batteryExempt'] != true)
              SignalButton(store.tr('Allow battery exemption',
                      'Izinkan pengecualian baterai'),
                  icon: Icons.battery_charging_full, onTap: () async {
                try {
                  await engine.invokeMethod('requestBatteryExemption');
                } catch (_) {}
                await store.refreshInfo();
                if (mounted) setState(() {});
              }),
          ])),
          settingsSection('About', Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('RailHost 0.1.3 · GPLv3 · Flutter', style: TextStyle(fontWeight: FontWeight.w600)),
            const Text('A Linux server on your Android phone. Ubuntu, projects, databases, and a terminal, without root.',
                style: TextStyle(color: muted, fontSize: 13)),
            Text('Local address: ${store.lanIp}',
                style: const TextStyle(color: muted, fontSize: 12, fontFamily: 'monospace')),
          ])),
        ]);
}
Widget settingsSection(String title, Widget child) => Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(title, style: const TextStyle(
                color: muted, fontSize: 15, fontWeight: FontWeight.w600))),
        RailCard(child: child),
        const SizedBox(height: 8),
      ]);

void showServiceSheet(BuildContext context, Svc svc) {
  showModalBottomSheet(context: context, isScrollControlled: true, backgroundColor: panel,
      builder: (_) => ServiceSheet(svc: svc));
}
class ServiceSheet extends StatefulWidget {
  final Svc svc;
  const ServiceSheet({super.key, required this.svc});
  @override State<ServiceSheet> createState() => _ServiceSheetState();
}
class _ServiceSheetState extends State<ServiceSheet> {
  String tab = 'Deployments';
  final visitedTabs = <String>{'Deployments'};
  @override void initState() { super.initState(); store.addListener(_r); }
  void _r() { if (mounted) setState(() {}); }
  @override void dispose() { store.removeListener(_r); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final svc = widget.svc;
    final running = store.running[svc.id] == true;
    return SizedBox(height: MediaQuery.of(context).size.height * 0.92,
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(children: [
          const SizedBox(height: 12),
          Row(children: [
            Icon(kindIcon(svc.kind), color: signal), const SizedBox(width: 8),
            Text(svc.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const Spacer(), StatusDot(running),
            IconButton(onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close, color: muted)),
          ]),
          Row(children: [
            Expanded(child: ServiceLink(svc: svc)),
            const Text('this phone · 1 instance', style: TextStyle(color: muted, fontSize: 12)),
          ]),
          const SizedBox(height: 8),
          SingleChildScrollView(scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final t in svc.isDatabase
                  ? ['Deployments', 'Variables', 'Database', 'Console', 'Settings']
                  : ['Deployments', 'Variables', 'Metrics', 'Console', 'Explorer', 'Settings'])
                InkWell(onTap: () => setState(() { tab = t; visitedTabs.add(t); }),
                  child: Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(border: Border(bottom: BorderSide(
                        color: tab == t ? signal : Colors.transparent, width: 2))),
                    child: Text(t, style: TextStyle(
                        color: tab == t ? Colors.white : muted, fontSize: 14,
                        fontWeight: tab == t ? FontWeight.w600 : FontWeight.normal)))),
            ])),
          const Divider(color: line, height: 1),
          // Staged-variable actions belong where variables are edited
          // or deployed, not on every service tab.
          if (store.varsStaged(svc) &&
              (tab == 'Deployments' || tab == 'Variables'))
            Container(width: double.infinity, margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: const Color(0xFF2A2110),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: amber)),
              child: Row(children: [
                const Expanded(child: Text('Variable changes staged. Deploy to apply them to the running process.',
                    style: TextStyle(fontSize: 13))),
                GhostButton('Discard', onTap: () {
                  svc.vars = Map.from(svc.appliedVars); store.save(); setState(() {});
                }),
                const SizedBox(width: 8),
                SignalButton('Deploy changes', onTap: () async {
                  if (running) await store.stop(svc);
                  await store.deploy(svc, 'Variable changes');
                }),
              ])),
          Expanded(child: Builder(builder: (_) {
            final tabs = svc.isDatabase
                ? ['Deployments', 'Variables', 'Database', 'Console', 'Settings']
                : ['Deployments', 'Variables', 'Metrics', 'Console', 'Explorer', 'Settings'];
            Widget tabPage(String t) => switch (t) {
                  'Deployments' => DeploymentsTab(svc: svc),
                  'Variables' => VariablesTab(svc: svc),
                  'Metrics' => MetricsTab(svc: svc),
                  'Database' => DatabaseTab(svc: svc),
                  'Console' => ConsoleTab(svc: svc),
                  'Explorer' => ExplorerTab(svc: svc),
                  _ => ServiceSettingsTab(svc: svc),
                };
            // Keep visited tabs mounted so the Console PTY and its
            // scrollback survive switching tabs.
            return IndexedStack(index: tabs.indexOf(tab), children: [
              for (final t in tabs)
                if (!visitedTabs.contains(t)) const SizedBox.shrink()
                else SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: tabPage(t)),
            ]);
          })),
          // Service lifecycle actions live only on Deployments. Other
          // tabs keep their full height for their own work.
          if (tab == 'Deployments')
            Padding(padding: const EdgeInsets.only(bottom: 16),
              child: Row(children: [
                if (running) ...[
                  GhostButton('Restart', onTap: () async { await store.stop(svc); await store.deploy(svc, 'Restart'); }),
                  const SizedBox(width: 8),
                  GhostButton('Stop', color: red, onTap: () => store.stop(svc)),
                ] else
                  SignalButton(svc.isDatabase ? 'Start database' : 'Deploy', icon: Icons.rocket_launch, onTap: () => store.deploy(svc)),
              ])),
        ])));
  }
}


class CopyLogsButton extends StatelessWidget {
  final String title; final Future<String> Function() text;
  const CopyLogsButton({super.key, required this.title, required this.text});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          icon: const Icon(Icons.content_copy, size: 16, color: muted),
          tooltip: 'Copy all logs', visualDensity: VisualDensity.compact,
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: await text()));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('All logs copied')));
            }
          }),
        IconButton(
          icon: const Icon(Icons.share, size: 16, color: muted),
          tooltip: 'Share logs', visualDensity: VisualDensity.compact,
          onPressed: () async => engine.invokeMethod('shareText',
              {'title': title, 'text': await text()})),
      ]);
}

class DeploymentsTab extends StatefulWidget {
  final Svc svc;
  const DeploymentsTab({super.key, required this.svc});
  @override State<DeploymentsTab> createState() => _DeploymentsTabState();
}
class _DeploymentsTabState extends State<DeploymentsTab> {
  // Expanded log panels are per deployment: opening an old failed
  // deployment shows ITS saved log, not the newest deployment's.
  final expanded = <String>{};
  String filter = '';
  Timer? _poll;
  @override void initState() {
    super.initState();
    // Only the newest deployment is live (its process is the one
    // writing to the native buffer). Older deployments render their
    // saved snapshot and are never refreshed from the live buffer.
    _poll = Timer.periodic(const Duration(seconds: 1), (_) {
      final deps = store.deployments
          .where((d) => d.svcId == widget.svc.id).toList();
      if (deps.isNotEmpty &&
          (expanded.contains(deps.first.id) ||
              deps.first.status == 'Building')) {
        loadLatestLogs(deps.first);
      }
    });
  }
  @override void dispose() { _poll?.cancel(); super.dispose(); }
  Future<void> loadLatestLogs(Deployment dep) async {
    final before = dep.logs.length;
    await store.snapshotDeploymentLogs(dep, widget.svc);
    if (dep.logs.length != before && dep.status != 'Building') {
      await store.save(); // persist runtime lines of the live deployment
    }
    if (mounted) setState(() {});
  }
  @override
  Widget build(BuildContext context) {
    final deps = store.deployments.where((d) => d.svcId == widget.svc.id).toList();
    if (deps.isEmpty) {
      return const RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('No deployments yet', style: TextStyle(fontWeight: FontWeight.w600)),
        Text('Deploy this service to run it on this phone.', style: TextStyle(color: muted, fontSize: 13)),
      ]));
    }
    return Column(children: [
      for (var i = 0; i < deps.length; i++)
        Builder(builder: (context) {
          final d = deps[i];
          final isLatest = i == 0;
          final showLogs = expanded.contains(d.id);
          final logs = d.logs;
          return RailCard(
          color: d.status == 'Active' ? const Color(0xFF0F2A1A) : card,
          borderColor: d.status == 'Active' ? const Color(0xFF1E5C38) : line,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(d.status.toUpperCase(), style: TextStyle(
                  color: d.status == 'Active' ? green : d.status == 'Failed' ? red : muted,
                  fontSize: 11, fontWeight: FontWeight.bold)),
              const Spacer(),
              Text(ago(d.at), style: const TextStyle(color: muted, fontSize: 12)),
            ]),
            Text('${widget.svc.name} · ${d.trigger}',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            Text(DateTime.fromMillisecondsSinceEpoch(d.at).toString().substring(0, 16),
                style: const TextStyle(color: muted, fontSize: 12)),
            if (d.status == 'Active')
              const Text('Deployment successful', style: TextStyle(color: green, fontSize: 13)),
            if (d.status == 'Failed')
              const Text('Deployment failed — see logs', style: TextStyle(color: red, fontSize: 13)),
            if (d.status == 'Building')
              const Text('Installing runtime and starting…', style: TextStyle(color: amber, fontSize: 13)),
            InkWell(onTap: () {
                  setState(() => showLogs
                      ? expanded.remove(d.id) : expanded.add(d.id));
                  if (!showLogs && isLatest) loadLatestLogs(d);
                },
                child: Padding(padding: const EdgeInsets.only(top: 6),
                    child: Text(showLogs ? 'Hide logs' : 'View logs',
                        style: const TextStyle(color: blue, fontSize: 13)))),
            if (showLogs) ...[
              Row(children: [
                Expanded(child: Text(
                    'Logs · ${logs.length} lines · '
                    '${isLatest ? 'live' : 'saved with this deployment'}',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
                CopyLogsButton(
                  title: 'RailHost logs: ${widget.svc.name}',
                  text: () async {
                    if (isLatest) await loadLatestLogs(d);
                    return 'RailHost logs: ${widget.svc.name} (${widget.svc.kind}, port ${widget.svc.port})\n'
                      'Deployment: ${d.status} · ${d.trigger} · ${DateTime.fromMillisecondsSinceEpoch(d.at)}\n\n'
                      '${d.logs.isEmpty ? "(no log lines)" : d.logs.join("\n")}';
                  }),
              ]),
              Padding(padding: const EdgeInsets.symmetric(vertical: 6),
                child: TextField(onChanged: (v) => setState(() => filter = v),
                    decoration: const InputDecoration(hintText: 'Filter logs…',
                        hintStyle: TextStyle(color: muted)))),
              Container(width: double.infinity, constraints: const BoxConstraints(maxHeight: 520),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: const Color(0xFF0C0B09),
                    borderRadius: BorderRadius.circular(8)),
                child: SingleChildScrollView(child: SelectableText(
                  logs.where((l) => l.toLowerCase().contains(filter.toLowerCase())).isEmpty
                      ? 'No log lines saved for this deployment.'
                      : logs.where((l) => l.toLowerCase().contains(filter.toLowerCase()))
                          .toList().reversed.take(2000).toList().reversed.join('\n'),
                  style: const TextStyle(color: Color(0xFFD1D5DB),
                      fontSize: 11, fontFamily: 'monospace')))),
            ],
          ]));
        }),
    ]);
  }
}

class VariablesTab extends StatefulWidget {
  final Svc svc;
  const VariablesTab({super.key, required this.svc});
  @override State<VariablesTab> createState() => _VariablesTabState();
}
class _VariablesTabState extends State<VariablesTab> {
  final rawC = TextEditingController();
  bool raw = false; final reveal = <String>{};
  String envStatus = '';
  @override void initState() {
    super.initState();
    // Opening Variables syncs from .env (or copies .env.example).
    store.syncEnvFromFile(widget.svc).then((msg) {
      if (mounted) setState(() => envStatus = msg);
    }).catchError((Object e) {
      if (mounted) setState(() => envStatus = 'Env sync failed: $e');
    });
  }
  Future<void> persistVars({String? existing}) async {
    final error =
        await store.syncEnvToFile(widget.svc, existing: existing);
    await store.save();
    if (mounted) {
      setState(() => envStatus =
          error ?? '.env and Variables are in sync.');
    }
  }

  Future<void> showVariableForm({String? existingName}) async {
    final svc = widget.svc;
    final nameC = TextEditingController(text: existingName ?? '');
    final valueC = TextEditingController(
        text: existingName == null ? '' : (svc.vars[existingName] ?? ''));
    var showValue = existingName == null;
    String? error;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(existingName == null
              ? 'Tambah variabel / New variable'
              : 'Ubah variabel / Edit variable'),
          content: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Nama variabel / Variable name',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              const SizedBox(height: 6),
              TextField(
                controller: nameC,
                autofocus: existingName == null,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  hintText: 'Contoh: API_KEY',
                  helperText: 'Huruf, angka, dan garis bawah. Contoh: FIRMS_MAP_KEY',
                ),
              ),
              const SizedBox(height: 16),
              const Text('Isi / Value',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              const SizedBox(height: 6),
              TextField(
                controller: valueC,
                obscureText: !showValue,
                minLines: 1,
                maxLines: 4,
                decoration: InputDecoration(
                  hintText: 'Contoh: abc123',
                  helperText: 'Isi rahasia atau pengaturan untuk service ini.',
                  suffixIcon: IconButton(
                    tooltip: showValue ? 'Sembunyikan isi' : 'Lihat isi',
                    onPressed: () => setDialogState(() => showValue = !showValue),
                    icon: Icon(showValue ? Icons.visibility_off : Icons.visibility),
                  ),
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: 10),
                Text(error!, style: const TextStyle(color: red, fontSize: 13)),
              ],
              const SizedBox(height: 12),
              const Text(
                'Setelah disimpan, tekan Deploy changes supaya service memakai nilai baru.',
                style: TextStyle(color: muted, fontSize: 12),
              ),
            ],
          )),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Batal / Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final name = nameC.text.trim().toUpperCase();
                if (!RegExp(r'^[A-Z_][A-Z0-9_]*$').hasMatch(name)) {
                  setDialogState(() => error =
                      'Nama belum benar. Pakai huruf, angka, dan garis bawah, misalnya API_KEY.');
                  return;
                }
                if (existingName != null && existingName != name) {
                  svc.vars.remove(existingName);
                }
                svc.vars[name] = valueC.text;
                persistVars();
                Navigator.pop(dialogContext, true);
              },
              child: const Text('Simpan / Save'),
            ),
          ],
        ),
      ),
    );
    // Dialog exit animation may still rebuild its fields after the
    // route future completes, so do not dispose controllers here.
    if (saved == true && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final svc = widget.svc;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (svc.isDatabase) DbConnectionCard(svc: svc),
      Row(children: [
        SignalButton('New Variable', icon: Icons.add,
            onTap: () => showVariableForm()),
        const SizedBox(width: 8),
        GhostButton('Raw Editor', onTap: () async {
              if (!raw) {
                // Load the real .env so comments are visible and kept.
                rawC.text = await store.readEnvFile(svc) ?? formatEnv(svc.vars);
              }
              if (mounted) setState(() => raw = !raw);
            }),
      ]),
      const SizedBox(height: 10),
      const Text(
        'Variabel adalah pengaturan untuk service ini, misalnya API key atau alamat database. '
        'Perubahan baru dipakai setelah kamu tekan Deploy changes. '
        'Variables dan file .env selalu sinkron: ubah di sini tertulis ke .env, '
        'ubah .env di Explorer muncul di sini.',
        style: TextStyle(color: muted, fontSize: 12)),
      if (envStatus.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 6),
          child: Text(envStatus,
              style: const TextStyle(color: blue, fontSize: 12))),
      if (!svc.isDatabase && store.services.any((x) => x.kind == 'Database')) ...[
        const SizedBox(height: 12),
        const Text('Sambungkan database / Connect a database',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        const Text('Ketuk tombol ini untuk mengisi DATABASE_URL dan DB_HOST/DB_PORT/DB_DATABASE/DB_USERNAME/DB_PASSWORD otomatis.',
            style: TextStyle(color: muted, fontSize: 12)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final db in store.services.where((x) => x.kind == 'Database'))
            GhostButton('Pakai database ${db.name}', onTap: () {
              store.linkDatabase(svc, db);
              persistVars();
            }),
        ]),
      ],
      if (svc.vars.isEmpty) ...[
        const SizedBox(height: 12),
        Container(width: double.infinity, padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(border: Border.all(color: line),
              borderRadius: BorderRadius.circular(6)),
          child: Column(children: [
            const Text('Belum ada variabel / No variables yet',
                style: TextStyle(fontWeight: FontWeight.w600)),
            const Text('Ketuk New Variable, lalu isi nama dan isinya.',
                style: TextStyle(color: muted, fontSize: 13)),
            const SizedBox(height: 8),
            SignalButton('New Variable', icon: Icons.add,
                onTap: () => showVariableForm()),
          ])),
      ],
      for (final e in svc.vars.entries.toList())
        Padding(padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Expanded(child: InkWell(
              onTap: () => showVariableForm(existingName: e.key),
              child: Padding(padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(e.key, style: const TextStyle(
                      fontFamily: 'monospace', fontSize: 13, fontWeight: FontWeight.w600)),
                  Text(reveal.contains(e.key) ? e.value : '••••••••',
                      style: const TextStyle(color: muted, fontFamily: 'monospace', fontSize: 13)),
                ])),
            )),
            IconButton(tooltip: 'Ubah / Edit',
                onPressed: () => showVariableForm(existingName: e.key),
                icon: const Icon(Icons.edit, color: muted, size: 17)),
            IconButton(tooltip: 'Salin isi / Copy value',
                onPressed: () => Clipboard.setData(ClipboardData(text: e.value)),
                icon: const Icon(Icons.content_copy, color: muted, size: 16)),
            IconButton(tooltip: reveal.contains(e.key) ? 'Sembunyikan' : 'Lihat isi',
                onPressed: () => setState(() =>
                    reveal.contains(e.key) ? reveal.remove(e.key) : reveal.add(e.key)),
                icon: Icon(reveal.contains(e.key) ? Icons.visibility_off : Icons.visibility,
                    color: muted, size: 18)),
            IconButton(tooltip: 'Hapus / Delete',
                onPressed: () async {
                  final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                            backgroundColor: panel,
                            title: Text('Delete ${e.key}?'),
                            content: const Text(
                                'The variable is removed from this '
                                'service and .env on save.'),
                            actions: [
                              GhostButton('Cancel',
                                  onTap: () => Navigator.pop(ctx, false)),
                              SignalButton('Delete',
                                  onTap: () => Navigator.pop(ctx, true)),
                            ]));
                  if (ok == true) {
                    svc.vars.remove(e.key);
                    persistVars();
                  }
                },
                icon: const Icon(Icons.delete, color: red, size: 18)),
          ])),
      if (raw) ...[
        const SizedBox(height: 8),
        const Text('Raw Editor: satu variabel per baris, format NAMA=isi. '
            'Baris komentar diawali # tidak menjadi variabel dan tetap disimpan.',
            style: TextStyle(color: muted, fontSize: 12)),
        TextField(controller: rawC, maxLines: 6,
            decoration: const InputDecoration(hintText: 'API_KEY=abc123')),
        const SizedBox(height: 8),
        SignalButton('Save variables', onTap: () {
          svc.vars = parseEnv(rawC.text);
          raw = false;
          persistVars(existing: rawC.text);
        }),
      ],
      const SizedBox(height: 12),
      RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Dibuat otomatis oleh RailHost / Added by RailHost',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        for (final v in ['PORT=${svc.port}', 'RAILHOST_SERVICE_NAME=${svc.name}',
            'RAILHOST_ENVIRONMENT=production', 'RAILHOST_VOLUME_PATH=/root/data/${svc.name}'])
          Text(v, style: const TextStyle(color: muted, fontSize: 12, fontFamily: 'monospace')),
      ])),
    ]);
  }
}

Widget copyValueButton(BuildContext context, String label, String value) =>
    GhostButton(label, onTap: () async {
      await Clipboard.setData(ClipboardData(text: value));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$label copied')));
      }
    });

// Connection details exactly as another service (or a LAN client) needs
// them, with copy buttons. Password stays masked until revealed.
class DbConnectionCard extends StatefulWidget {
  final Svc svc;
  const DbConnectionCard({super.key, required this.svc});
  @override State<DbConnectionCard> createState() => _DbConnectionCardState();
}
class _DbConnectionCardState extends State<DbConnectionCard> {
  bool reveal = false;
  Widget row(String label, String value, {bool secret = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          SizedBox(width: 92, child: Text(label,
              style: const TextStyle(color: muted, fontSize: 12))),
          Expanded(child: SelectableText(
              secret && !reveal ? '••••••••••••' : value,
              style: const TextStyle(fontSize: 12, fontFamily: 'monospace'))),
          IconButton(tooltip: 'Copy $label', visualDensity: VisualDensity.compact,
              onPressed: () => Clipboard.setData(ClipboardData(text: value)),
              icon: const Icon(Icons.content_copy, color: muted, size: 15)),
        ]));
  @override
  Widget build(BuildContext context) {
    final svc = widget.svc;
    store.normalizeDatabase(svc);
    final sqlite = svc.dbEngine == 'sqlite';
    return RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Icon(Icons.storage, color: signal, size: 18), const SizedBox(width: 8),
        Text('${svc.engineLabel} connection',
            style: const TextStyle(fontWeight: FontWeight.w600)),
        const Spacer(), StatusDot(store.running[svc.id] == true),
      ]),
      const SizedBox(height: 6),
      if (sqlite) ...[
        row('Path', '/root/data/${svc.name}/${svc.dbName}.db'),
        row('DATABASE_URL', store.dbUrl(svc)),
      ] else ...[
        row('Host', '127.0.0.1'),
        row('Port', '${svc.port}'),
        row('Database', svc.dbName),
        row('User', svc.dbUser),
        row('Password', svc.dbPassword, secret: true),
        row('DATABASE_URL', store.dbUrl(svc), secret: true),
      ],
      Wrap(spacing: 8, runSpacing: 8, children: [
        copyValueButton(context, 'Copy DATABASE_URL', store.dbUrl(svc)),
        if (!sqlite)
          GhostButton(reveal ? 'Hide password' : 'Reveal password',
              onTap: () => setState(() => reveal = !reveal)),
      ]),
      const Padding(padding: EdgeInsets.only(top: 8),
        child: Text('This database listens on 127.0.0.1 only, so other '
            'services on this phone can connect but devices on your '
            'Wi-Fi cannot. Treat the password like a secret.',
            style: TextStyle(color: muted, fontSize: 12))),
    ]));
  }
}

class DatabaseTab extends StatefulWidget {
  final Svc svc;
  const DatabaseTab({super.key, required this.svc});
  @override State<DatabaseTab> createState() => _DatabaseTabState();
}
class _DatabaseTabState extends State<DatabaseTab> {
  List<String> tables = [];
  String? selected;
  List<List<String>> rows = [];
  String status = '';
  bool loading = false;
  final queryC = TextEditingController(text: 'SELECT 1 AS ok;');

  bool get running => store.running[widget.svc.id] == true;
  bool get canQuery => store.installed &&
      (running || widget.svc.dbEngine == 'sqlite');

  @override void initState() {
    super.initState();
    store.normalizeDatabase(widget.svc);
    if (canQuery) loadTables();
  }

  Future<Map<dynamic, dynamic>> runSql(String sql, {bool header = true}) async {
    final svc = widget.svc;
    final r = await engine.invokeMethod('dbQuery', {
      'engine': svc.dbEngine, 'name': svc.name, 'port': svc.port,
      'dbName': svc.dbName, 'user': svc.dbUser, 'password': svc.dbPassword,
      'sql': base64Encode(utf8.encode(sql)), 'header': header,
    });
    return Map<dynamic, dynamic>.from(r ?? {});
  }

  List<List<String>> parseTsv(String out) {
    final lines = out.split('\n')
        .where((l) => l.trim().isNotEmpty && !RegExp(r'^\(\d+ rows?\)$').hasMatch(l.trim()))
        .toList();
    return lines.map((l) => l.split('\t')).toList();
  }

  String tablesSql() => switch (widget.svc.dbEngine) {
        'mariadb' => 'SELECT TABLE_NAME FROM information_schema.TABLES '
            'WHERE TABLE_SCHEMA = DATABASE() ORDER BY TABLE_NAME;',
        'postgresql' => "SELECT tablename FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename;",
        'redis' => 'KEYS *',
        _ => "SELECT name FROM sqlite_master WHERE type IN ('table','view') "
            "AND name NOT LIKE 'sqlite_%' ORDER BY name;",
      };

  Future<void> loadTables() async {
    setState(() { loading = true; status = ''; });
    try {
      final r = await runSql(tablesSql(), header: false);
      if (r['ok'] != true) {
        status = 'Could not list tables. Is the database running?\n${r['output'] ?? ''}';
        tables = [];
      } else {
        tables = parseTsv((r['output'] ?? '').toString())
            .map((row) => row.first.trim()).where((t) => t.isNotEmpty).toList();
        status = tables.isEmpty
            ? 'No tables yet. Create one with the query editor below.'
            : '${tables.length} table(s). Tap a table to see its rows.';
      }
    } catch (e) { status = 'Could not list tables: $e'; }
    if (mounted) setState(() => loading = false);
  }

  Future<void> openTable(String table) async {
    if (!RegExp(r'^[A-Za-z0-9_]+$').hasMatch(table)) {
      setState(() => status = 'Table name "$table" cannot be opened safely here; use the query editor.');
      return;
    }
    setState(() { loading = true; selected = table; status = ''; });
    final quoted = widget.svc.dbEngine == 'mariadb' ? '`$table`' : '"$table"';
    try {
      final r = await runSql('SELECT * FROM $quoted LIMIT 100;');
      if (r['ok'] != true) {
        status = 'Query failed:\n${r['output'] ?? ''}'; rows = [];
      } else {
        rows = parseTsv((r['output'] ?? '').toString());
        status = rows.length <= 1
            ? '$table is empty.' : '$table · first ${rows.length - 1} row(s)';
      }
    } catch (e) { status = 'Query failed: $e'; }
    if (mounted) setState(() => loading = false);
  }

  Future<void> runQuery() async {
    final sql = queryC.text.trim();
    if (sql.isEmpty) return;
    if (RegExp(r'\b(drop|delete|truncate|alter)\b', caseSensitive: false).hasMatch(sql)) {
      final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        backgroundColor: panel, title: const Text('Run destructive SQL?'),
        content: Text(sql, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
        actions: [
          GhostButton('Cancel', onTap: () => Navigator.pop(ctx, false)),
          SignalButton('Run it', onTap: () => Navigator.pop(ctx, true)),
        ]));
      if (ok != true) return;
    }
    setState(() { loading = true; selected = null; status = ''; });
    try {
      final r = await runSql(sql);
      rows = parseTsv((r['output'] ?? '').toString());
      status = r['ok'] == true
          ? (rows.isEmpty ? 'Query ran. No rows returned.' : 'Query ran · ${rows.length} line(s) returned.')
          : 'Query failed:\n${r['output'] ?? ''}';
      if (r['ok'] == true) loadTables();
    } catch (e) { status = 'Query failed: $e'; }
    if (mounted) setState(() => loading = false);
  }

  Widget resultGrid() {
    if (rows.isEmpty) return const SizedBox.shrink();
    final cols = rows.map((r) => r.length).reduce(max);
    return Container(width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 320),
      decoration: BoxDecoration(color: const Color(0xFF0C0B09),
          borderRadius: BorderRadius.circular(6), border: Border.all(color: line)),
      child: SingleChildScrollView(
        child: SingleChildScrollView(scrollDirection: Axis.horizontal,
          child: DataTable(
            headingRowHeight: 36, dataRowMinHeight: 32, dataRowMaxHeight: 44,
            columns: [
              for (var i = 0; i < cols; i++)
                DataColumn(label: Text(
                    rows.first.length > i ? rows.first[i] : '',
                    style: const TextStyle(color: muted, fontSize: 12,
                        fontFamily: 'monospace', fontWeight: FontWeight.w600))),
            ],
            rows: [
              for (final row in rows.skip(1))
                DataRow(cells: [
                  for (var i = 0; i < cols; i++)
                    DataCell(SelectableText(row.length > i ? row[i] : '',
                        style: const TextStyle(fontSize: 12, fontFamily: 'monospace'))),
                ]),
            ],
          ))));
  }

  @override
  Widget build(BuildContext context) {
    final svc = widget.svc;
    if (!store.installed) return const SetupCard();
    final apps = store.services.where((s) => !s.isDatabase).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      DbConnectionCard(svc: svc),
      if (!canQuery)
        RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Database is stopped', style: TextStyle(fontWeight: FontWeight.w600)),
          const Text('Start it to browse tables and run queries. '
              'First start installs the server package and creates the database and user.',
              style: TextStyle(color: muted, fontSize: 13)),
          const SizedBox(height: 8),
          SignalButton('Start database', icon: Icons.play_arrow, onTap: () async {
            await store.deploy(svc, 'Start database');
            if (mounted) { setState(() {}); loadTables(); }
          }),
        ])),
      RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(svc.dbEngine == 'redis' ? 'Keys' : 'Tables',
              style: const TextStyle(fontWeight: FontWeight.w600)),
          const Spacer(),
          GhostButton('Refresh', onTap: canQuery && !loading ? loadTables : null),
        ]),
        if (loading)
          const Padding(padding: EdgeInsets.all(12),
              child: Center(child: CircularProgressIndicator(color: signal))),
        if (status.isNotEmpty)
          Padding(padding: const EdgeInsets.symmetric(vertical: 6),
              child: SelectableText(status,
                  style: const TextStyle(color: blue, fontSize: 13))),
        if (tables.isNotEmpty)
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final t in tables)
              InkWell(onTap: () => openTable(t),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                      color: selected == t ? signal : panel,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: line)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.table_chart, size: 15,
                        color: selected == t ? const Color(0xFF171207) : muted),
                    const SizedBox(width: 6),
                    Text(t, style: TextStyle(fontSize: 13, fontFamily: 'monospace',
                        color: selected == t ? const Color(0xFF171207) : null)),
                  ]))),
          ]),
        const SizedBox(height: 10),
        resultGrid(),
      ])),
      RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Query', style: TextStyle(fontWeight: FontWeight.w600)),
        const Text('Runs inside Ubuntu on this phone against this database only.',
            style: TextStyle(color: muted, fontSize: 12)),
        const SizedBox(height: 8),
        TextField(controller: queryC, maxLines: 5, minLines: 3,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            decoration: const InputDecoration(
                hintText: 'SELECT * FROM users LIMIT 20;',
                hintStyle: TextStyle(color: muted))),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          SignalButton(loading ? 'Running…' : 'Run query', icon: Icons.play_arrow,
              onTap: canQuery && !loading ? runQuery : null),
          GhostButton('New table template', onTap: () => setState(() =>
              queryC.text = 'CREATE TABLE IF NOT EXISTS example (\n'
                  '  id INTEGER PRIMARY KEY,\n  name TEXT\n);')),
        ]),
      ])),
      RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Link to a project service', style: TextStyle(fontWeight: FontWeight.w600)),
        const Text('Stages DATABASE_URL and DB_* as variable references in that service. '
            'Deploy that service to apply it; the value always follows this database.',
            style: TextStyle(color: muted, fontSize: 12)),
        const SizedBox(height: 8),
        if (apps.isEmpty)
          const Text('No app services yet. Import a project first, then link it here.',
              style: TextStyle(color: muted, fontSize: 13)),
        for (final app in apps)
          Padding(padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Icon(kindIcon(app.kind), color: signal, size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text(app.name)),
              if (app.vars['DATABASE_URL'] == '\${{${svc.name}.DATABASE_URL}}')
                const Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.link, color: green, size: 16), SizedBox(width: 4),
                  Text('Linked', style: TextStyle(color: green, fontSize: 12)),
                ])
              else
                GhostButton('Link DATABASE_URL', onTap: () {
                  store.linkDatabase(app, svc);
                  store.log('Linked ${app.name} to database ${svc.name}');
                  store.save(); setState(() {});
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
                      'Database variables staged in ${app.name}. Deploy ${app.name} to apply.')));
                }),
            ])),
      ])),
    ]);
  }
}

class MetricsTab extends StatefulWidget {
  final Svc svc;
  const MetricsTab({super.key, required this.svc});
  @override State<MetricsTab> createState() => _MetricsTabState();
}
class _MetricsTabState extends State<MetricsTab> {
  bool paused = false;
  final cpuHist = <double>[], memHist = <double>[], netHist = <double>[];
  List<num> lastProxy = [0, 0];
  DateTime? lastAt;
  Timer? timer;
  Future<void> _sample() async {
    if (paused) return;
    await store.refreshInfo();
    cpuHist.add(((store.info['cpuPercent'] ?? 0) as num).toDouble().clamp(0, 100));
    final total = (store.info['memTotal'] ?? 0) as num;
    final avail = (store.info['memAvail'] ?? 0) as num;
    memHist.add(total > 0 ? 100 * (total - avail) / total : 0);
    final proxy = store.proxyBytes(widget.svc);
    final now = DateTime.now();
    if (lastAt != null) {
      final secs = now.difference(lastAt!).inMilliseconds / 1000;
      if (secs > 0) {
        final bytes = (proxy[0] - lastProxy[0]) + (proxy[1] - lastProxy[1]);
        netHist.add(bytes < 0 ? 0 : bytes / secs / 1024);
      }
    }
    lastProxy = proxy; lastAt = now;
    for (final h in [cpuHist, memHist, netHist]) {
      while (h.length > 60) { h.removeAt(0); }
    }
    if (mounted) setState(() {});
  }
  @override void initState() {
    super.initState();
    _sample();
    Future<void>.delayed(const Duration(seconds: 1), _sample);
    timer = Timer.periodic(const Duration(seconds: 2), (_) => _sample());
  }
  @override void dispose() { timer?.cancel(); super.dispose(); }
  Widget metricCard(String title, List<double> data, Color color,
          {String unit = '%'}) {
    final peak = unit == '%'
        ? 100.0
        : data.fold<double>(1, (m, v) => v > m ? v : m);
    return RailCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const Spacer(),
            Text(data.isEmpty ? '—'
                : '${data.last.toStringAsFixed(unit == '%' ? 0 : 1)}$unit',
                style: const TextStyle(color: muted, fontSize: 12, fontFamily: 'monospace')),
          ]),
          SizedBox(height: 80, width: double.infinity,
              child: CustomPaint(painter: _Line(
                  data.map((v) => v / peak * 100).toList(), color))),
          Text(paused ? 'Paused' : '● Live · this phone',
              style: TextStyle(color: paused ? muted : green, fontSize: 11)),
        ]));
  }
  @override
  Widget build(BuildContext context) => Column(children: [
        Row(children: [
          Expanded(child: Text(
              'Live · last ${cpuHist.length} samples, about '
              '${cpuHist.length * 2} seconds',
              style: const TextStyle(color: muted, fontSize: 12))),
          GhostButton(paused ? 'Resume live' : 'Pause live',
              onTap: () => setState(() => paused = !paused)),
        ]),
        const SizedBox(height: 10),
        metricCard(store.info['cpuSource'] == 'phone'
            ? 'CPU (phone)' : 'CPU (RailHost + services)', cpuHist, blue),
        metricCard('Memory', memHist, signal),
        metricCard('Network KB/s (proxy)', netHist, green, unit: ' KB/s'),
        RailCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Network (proxy traffic)',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          Text('↓ ${fmtBytes(store.proxyBytes(widget.svc)[1])} · '
              '↑ ${fmtBytes(store.proxyBytes(widget.svc)[0])} through the local '
              'reverse proxy. Direct port access is not counted.',
              style: const TextStyle(color: muted, fontSize: 12)),
        ])),
      ]);
}
class _Line extends CustomPainter {
  final List<double> data; final Color color;
  _Line(this.data, this.color);
  @override void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    final path = Path();
    for (var i = 0; i < data.length; i++) {
      final x = size.width * i / (data.length - 1);
      final y = size.height * (1 - data[i] / 100);
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(path, Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 2.5);
  }
  @override bool shouldRepaint(covariant _Line old) => true;
}


// Full Ubuntu terminal with a real PTY (Termux terminal-emulator /
// terminal-view, Apache-2.0): type directly, output streams live,
// full-screen programs (vim, htop, apt progress) render correctly.
const ptyChannel = MethodChannel('railhost/pty');

// One native->Dart handler for every PTY, dispatched by session id.
// (Each TerminalView used to overwrite the handler, so with several
// sessions only the last-mounted one heard modifier/More events.)
final _ptyListeners = <String, void Function(MethodCall)>{};
bool _ptyHandlerReady = false;
void _listenPty(String id, void Function(MethodCall) fn) {
  _ptyListeners[id] = fn;
  if (_ptyHandlerReady) return;
  _ptyHandlerReady = true;
  ptyChannel.setMethodCallHandler((call) async {
    final id = (call.arguments as Map?)?['id'] as String?;
    if (id != null) _ptyListeners[id]?.call(call);
  });
}

Future<int> terminalFontSize() async =>
    await ptyChannel.invokeMethod<int>('getFontSize') ?? 24;
Future<void> setTerminalFontSize(int size) =>
    ptyChannel.invokeMethod('setFontSize', {'size': size.clamp(12, 48)});

/// "More…" terminal settings: font size (same value pinch zoom sets),
/// paste, clear. Opened from the shortcut-bar menu and from the native
/// text-selection More… item, which used to do nothing because no
/// context menu was registered for the terminal view.
void showTerminalMore(BuildContext context, String id,
    {VoidCallback? onNewSession}) {
  int? font;
  showModalBottomSheet<void>(context: context, isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      font ??= 24;
      terminalFontSize().then((v) { if (ctx.mounted && v != font) setState(() => font = v); });
      Future<void> bump(int d) async {
        final next = (font! + d).clamp(12, 48);
        setState(() => font = next);
        await setTerminalFontSize(next);
      }
      return SafeArea(child: Wrap(children: [
        const ListTile(leading: RailMark(size: 26),
            title: Text('Terminal', style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text('More… settings', style: TextStyle(color: muted, fontSize: 12))),
        ListTile(leading: const Icon(Icons.text_fields, color: signal),
            title: Text('Font size: $font'),
            subtitle: const Text('Pinch the terminal to zoom in or out',
                style: TextStyle(color: muted, fontSize: 12)),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(icon: const Icon(Icons.remove), onPressed: () => bump(-2)),
              IconButton(icon: const Icon(Icons.add), onPressed: () => bump(2)),
            ])),
        ListTile(leading: const Icon(Icons.restart_alt, color: signal),
            title: const Text('Reset font size'),
            onTap: () async { setState(() => font = 24); await setTerminalFontSize(24); }),
        if (onNewSession != null)
          ListTile(leading: const Icon(Icons.add_box_outlined, color: signal),
              title: const Text('New session'),
              onTap: () { Navigator.pop(ctx); onNewSession(); }),
        ListTile(leading: const Icon(Icons.content_paste, color: signal),
            title: const Text('Paste'),
            onTap: () { Navigator.pop(ctx);
              ptyChannel.invokeMethod('paste', {'id': id}); }),
        ListTile(leading: const Icon(Icons.cleaning_services_outlined, color: signal),
            title: const Text('Clear terminal'),
            onTap: () { Navigator.pop(ctx);
              ptyChannel.invokeMethod('key', {'id': id, 'data': '\x0c'}); }),
      ]));
    }));
}

class TerminalView extends StatefulWidget {
  final String title, startDir;
  final String? sessionId;
  final VoidCallback? onMenu;
  final VoidCallback? onNewSession;
  const TerminalView({super.key, required this.title, this.startDir = '/root',
      this.sessionId, this.onMenu, this.onNewSession});
  @override State<TerminalView> createState() => _TerminalViewState();
}
class _TerminalViewState extends State<TerminalView> {
  late final String id = widget.sessionId ??
      'pty-${widget.title}-${widget.startDir}'; // stable: native reuses the live session
  bool ctrl = false, alt = false; // sticky modifiers, like Termux extra keys
  @override void initState() {
    super.initState();
    // Native clears a sticky modifier after the next key uses it and
    // reports back so the highlight does not lie. Native also sends
    // 'more' when the text-selection More… item is tapped.
    _listenPty(id, (call) {
      if (!mounted) return;
      if (call.method == 'modifier') {
        setState(() { ctrl = call.arguments['ctrl'] == true;
                      alt = call.arguments['alt'] == true; });
      } else if (call.method == 'more') {
        showTerminalMore(context, id, onNewSession: widget.onNewSession);
      }
    });
  }
  @override void dispose() { _ptyListeners.remove(id); super.dispose(); }
  void sendKey(String data) =>
      ptyChannel.invokeMethod('key', {'id': id, 'data': data});
  void toggleModifier(bool isCtrl) {
    setState(() { if (isCtrl) { ctrl = !ctrl; } else { alt = !alt; } });
    ptyChannel.invokeMethod('modifier', {'id': id, 'ctrl': ctrl, 'alt': alt});
  }
  Widget key(String label, {String? data, VoidCallback? onTap, bool active = false, IconData? icon}) =>
    Expanded(child: InkWell(onTap: onTap ?? () => sendKey(data ?? ''),
      child: Container(height: 38, alignment: Alignment.center,
        color: active ? signal : const Color(0xFF0C0B09),
        child: icon != null
            ? Icon(icon, size: 17, color: active ? const Color(0xFF171207) : Colors.white)
            : Text(label, style: TextStyle(fontSize: 12, fontFamily: 'monospace',
                color: active ? const Color(0xFF171207) : Colors.white,
                fontWeight: active ? FontWeight.bold : FontWeight.normal)))));
  @override
  Widget build(BuildContext context) {
    if (!store.installed) return const SetupCard();
    // Termux extra-keys layout, two rows of seven:
    // ESC  menu  TAB   HOME  up    END   PGUP
    // kbd  CTRL  ALT   left  down  right PGDN
    return Column(children: [
      Expanded(child: Container(width: double.infinity, color: const Color(0xFF0C0B09),
          child: AndroidView(viewType: 'railhost/terminal',
            creationParams: {'id': id, 'startDir': widget.startDir},
            creationParamsCodec: const StandardMessageCodec()))),
      Container(color: const Color(0xFF0C0B09),
        padding: const EdgeInsets.only(bottom: 2),
        child: Column(children: [
          Row(children: [
            key('ESC', data: '\x1b'),
            key('', icon: Icons.menu,
                onTap: widget.onMenu ??
                    () => showTerminalMore(context, id,
                        onNewSession: widget.onNewSession)),
            key('TAB', data: '\t'),
            key('HOME', data: '\x1b[H'),
            key('↑', data: '\x1b[A'),
            key('END', data: '\x1b[F'),
            key('PGUP', data: '\x1b[5~'),
          ]),
          Row(children: [
            key('', icon: Icons.keyboard,
                onTap: () => ptyChannel.invokeMethod('keyboard', {'id': id})),
            key('CTRL', active: ctrl, onTap: () => toggleModifier(true)),
            key('ALT', active: alt, onTap: () => toggleModifier(false)),
            key('←', data: '\x1b[D'),
            key('↓', data: '\x1b[B'),
            key('→', data: '\x1b[C'),
            key('PGDN', data: '\x1b[6~'),
          ]),
        ])),
    ]);
  }
}

/// Terminal page with several live sessions, like Termux: each session
/// is its own PTY shell, switching keeps every shell, its running
/// command and scrollback alive. Sessions are managed from the
/// shortcut-bar menu (logo, page icons, session list, More… settings).
class TerminalPage extends StatefulWidget {
  final void Function(int) go;
  const TerminalPage({super.key, required this.go});
  @override State<TerminalPage> createState() => _TerminalPageState();
}
class _TerminalPageState extends State<TerminalPage> {
  final sessions = <({String id, String label})>[
    (id: 'pty-Ubuntu-/root', label: 'Session 1')];
  int active = 0;
  int next = 2;
  void newSession() => setState(() {
        sessions.add((id: 'pty-Ubuntu-${next}-${DateTime.now().millisecondsSinceEpoch}',
            label: 'Session $next'));
        next++;
        active = sessions.length - 1;
      });
  Future<void> closeSession(int i) async {
    final id = sessions[i].id;
    await ptyChannel.invokeMethod('close', {'id': id});
    if (!mounted) return;
    setState(() {
      sessions.removeAt(i);
      if (sessions.isEmpty) {
        sessions.add((id: 'pty-Ubuntu-${next}-${DateTime.now().millisecondsSinceEpoch}',
            label: 'Session $next'));
        next++;
      }
      active = active.clamp(0, sessions.length - 1);
    });
  }
  void showMenu() {
    showModalBottomSheet<void>(context: context, isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) =>
        SafeArea(child: SingleChildScrollView(child: Wrap(children: [
          const ListTile(leading: RailMark(size: 26),
              title: Text('RailHost', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('This phone · production',
                  style: TextStyle(color: muted, fontSize: 12))),
          for (final (i, name) in pageNames.indexed)
            ListTile(leading: Icon(pageIcons[i], color: signal),
                title: Text(name),
                onTap: () { Navigator.pop(ctx); widget.go(i); }),
          const Divider(color: line),
          const ListTile(leading: Icon(Icons.terminal, color: signal),
              title: Text('Terminal sessions',
                  style: TextStyle(fontWeight: FontWeight.w600))),
          for (final (i, s) in sessions.indexed)
            ListTile(
                leading: Icon(i == active
                    ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    color: i == active ? signal : muted),
                title: Text(s.label),
                trailing: IconButton(icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Close session',
                    onPressed: () async {
                      await closeSession(i); setSheet(() {});
                    }),
                onTap: () { setState(() => active = i); Navigator.pop(ctx); }),
          ListTile(leading: const Icon(Icons.add, color: signal),
              title: const Text('New session'),
              onTap: () { Navigator.pop(ctx); newSession(); }),
          ListTile(leading: const Icon(Icons.more_horiz, color: signal),
              title: const Text('More… terminal settings'),
              onTap: () { Navigator.pop(ctx);
                showTerminalMore(context, sessions[active].id,
                    onNewSession: newSession); }),
        ])))));
  }
  @override
  Widget build(BuildContext context) => IndexedStack(index: active, children: [
        for (final s in sessions)
          TerminalView(key: ValueKey(s.id), title: 'Ubuntu',
              sessionId: s.id, onMenu: showMenu, onNewSession: newSession),
      ]);
}

class ConsoleTab extends StatelessWidget {
  final Svc svc;
  const ConsoleTab({super.key, required this.svc});
  @override
  Widget build(BuildContext context) => SizedBox(height: 520,
      child: TerminalView(title: svc.name, startDir: '/root/apps/${svc.name}'));
}

class ExplorerTab extends StatefulWidget {
  final Svc svc;
  const ExplorerTab({super.key, required this.svc});
  @override State<ExplorerTab> createState() => _ExplorerTabState();
}
class _ExplorerTabState extends State<ExplorerTab> {
  final expanded = <String>{''};
  final cache = <String, List<dynamic>>{};
  String status = ''; bool loading = true;
  @override void initState() { super.initState(); loadDir(''); }
  Future<void> loadDir(String path) async {
    try {
      cache[path] = await engine.invokeMethod('listFiles',
          {'service': widget.svc.name, 'path': path}) ?? [];
    } catch (e) { status = 'Could not list files: $e'; cache[path] = []; }
    if (mounted) setState(() => loading = false);
  }
  String join(String base, String name) => base.isEmpty ? name : '$base/$name';
  Future<void> openFile(String path) async {
    try {
      final content = await engine.invokeMethod('readFile',
          {'service': widget.svc.name, 'path': path}) ?? '';
      final text = content.toString();
      if (text.contains('\u0000') || text.length > 512 * 1024) {
        if (mounted) {
          setState(() => status =
              '$path looks binary or is larger than 512 KB; '
              'not opened as text so it cannot be corrupted.');
        }
        return;
      }
      if (!mounted) return;
      final result = await Navigator.push<String>(context,
          MaterialPageRoute(
              builder: (_) => EditorPage(svc: widget.svc, path: path,
                  initial: text)));
      if (mounted) {
        setState(() => status = switch (result) {
          'saved' => 'Saved $path. Redeploy or Restart to apply.',
          'discarded' => 'Discarded changes to $path.',
          _ => 'Closed $path without changes.',
        });
      }
    } catch (e) { setState(() => status = 'Cannot open $path: $e'); }
  }
  Future<void> refresh() async { cache.clear(); expanded.clear(); expanded.add(''); await loadDir(''); }
  Future<void> upload(String method, String label) async {
    setState(() => status = 'Opening picker…');
    store.startImport('$label to ${widget.svc.name}');
    try {
      final r = await engine.invokeMethod(method, {'service': widget.svc.name, 'path': ''});
      if (r == null) {
        store.finishImport();
        setState(() => status = 'Cancelled'); return;
      }
      store.finishImport();
      final m = Map<dynamic, dynamic>.from(r);
      if (m['kind'] != null) {
        widget.svc.kind = m['kind'].toString();
        widget.svc.command = m['command'].toString();
        store.save();
      }
      status = '$label: ${m['files']} file(s) copied. Redeploy to apply.';
      store.log('Uploaded files to ${widget.svc.name}');
    } catch (e) {
      final msg = e.toString().contains('Import cancelled')
          ? 'Upload cancelled. Files already copied stay in ${widget.svc.name}.'
          : 'Upload failed: $e';
      store.finishImport(msg);
      status = msg;
    }
    await refresh();
  }
  Future<void> download(String path, String name) async {
    try {
      final r = await engine.invokeMethod('downloadFile',
          {'service': widget.svc.name, 'path': path, 'fileName': name});
      setState(() => status = r == null ? 'Cancelled' : 'Downloaded $name');
    } catch (e) { setState(() => status = 'Download failed: $e'); }
  }
  Future<void> deleteEntry(String full, String name) async {
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      backgroundColor: panel, title: Text('Delete $name?'),
      content: const Text('This removes it from Ubuntu on this phone.'),
      actions: [
        GhostButton('Cancel', onTap: () => Navigator.pop(ctx, false)),
        SignalButton('Delete', onTap: () => Navigator.pop(ctx, true)),
      ]));
    if (ok == true) {
      await engine.invokeMethod('deleteFile', {'service': widget.svc.name, 'path': full});
      store.log('Deleted $name from ${widget.svc.name}');
      await refresh();
    }
  }
  List<Widget> tree(String path, int depth) {
    final out = <Widget>[];
    for (final e in cache[path] ?? []) {
      final name = e['name'].toString(); final full = join(path, name);
      final isDir = e['dir'] == true;
      out.add(InkWell(
        onTap: () async {
          if (isDir) {
            if (expanded.contains(full)) { expanded.remove(full); setState(() {}); }
            else { expanded.add(full); await loadDir(full); }
          } else { await openFile(full); }
        },
        child: Padding(padding: EdgeInsets.only(left: depth * 16.0, top: 4, bottom: 4),
          child: Row(children: [
            Icon(isDir ? (expanded.contains(full) ? Icons.folder_open : Icons.folder)
                       : Icons.description,
                color: isDir ? amber : muted, size: 17),
            const SizedBox(width: 6),
            Expanded(child: Text(name, style: TextStyle(fontSize: 13,
                fontFamily: 'monospace',
                color: muted))),
            if (!isDir) Text(fmtBytes((e['size'] as num?) ?? 0),
                style: const TextStyle(color: muted, fontSize: 11)),
            IconButton(tooltip: 'Download', visualDensity: VisualDensity.compact,
                onPressed: () => download(full, isDir ? '$name.zip' : name),
                icon: const Icon(Icons.download, color: muted, size: 16)),
            IconButton(tooltip: 'Delete', visualDensity: VisualDensity.compact,
                onPressed: () => deleteEntry(full, name),
                icon: const Icon(Icons.delete, color: red, size: 16)),
          ]))));
      if (isDir && expanded.contains(full)) out.addAll(tree(full, depth + 1));
    }
    return out;
  }
  @override
  Widget build(BuildContext context) {
    if (!store.installed) return const SetupCard();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text('/root/apps/${widget.svc.name}',
            style: const TextStyle(color: blue, fontSize: 12, fontFamily: 'monospace'))),
        GhostButton('.env', onTap: () async {
          await store.syncEnvFromFile(widget.svc);
          if (widget.svc.vars.isNotEmpty) await store.syncEnvToFile(widget.svc);
          await openFile('.env');
        }),
        const SizedBox(width: 8),
        GhostButton('Refresh', onTap: refresh),
      ]),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        SignalButton('Upload files', icon: Icons.upload_file,
            onTap: () => upload('importFiles', 'Files uploaded')),
        GhostButton('Upload folder', onTap: () => upload('importFolder', 'Folder uploaded')),
        GhostButton('Upload ZIP', onTap: () => upload('importZip', 'ZIP extracted')),
        GhostButton('New folder', onTap: () async {
          final c = TextEditingController();
          final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
            backgroundColor: panel, title: const Text('New folder'),
            content: TextField(controller: c,
                decoration: const InputDecoration(labelText: 'Folder name')),
            actions: [
              GhostButton('Cancel', onTap: () => Navigator.pop(ctx, false)),
              SignalButton('Create', onTap: () => Navigator.pop(ctx, true)),
            ]));
          if (ok == true && c.text.trim().isNotEmpty) {
            await engine.invokeMethod('makeDir',
                {'service': widget.svc.name, 'path': c.text.trim()});
            await refresh();
          }
        }),
        GhostButton('Download all (.zip)',
            onTap: () => download('', '${widget.svc.name}.zip')),
      ]),
      if (status.isNotEmpty)
        Padding(padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(status, style: const TextStyle(color: blue, fontSize: 13))),
      Container(width: double.infinity, constraints: const BoxConstraints(maxHeight: 520),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(6),
            border: Border.all(color: line)),
        child: loading
            ? const Center(child: CircularProgressIndicator(color: signal))
            : SingleChildScrollView(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: tree('', 0)))),
    ]);
  }
}

class EditorPage extends StatefulWidget {
  final Svc svc; final String path; final String initial;
  const EditorPage({super.key, required this.svc, required this.path, required this.initial});
  @override State<EditorPage> createState() => _EditorPageState();
}
class _EditorPageState extends State<EditorPage> {
  late final c = TextEditingController(text: widget.initial);
  bool dirty = false; bool saving = false;
  Future<bool> save() async {
    setState(() => saving = true);
    try {
      await engine.invokeMethod('writeFile', {'service': widget.svc.name,
          'path': widget.path, 'content': c.text});
      if (widget.path == '.env') {
        await store.syncEnvFromFile(widget.svc, force: true);
      }
      store.log('Edited ${widget.path} in ${widget.svc.name}');
      if (mounted) setState(() { dirty = false; saving = false; });
      return true;
    } catch (e) {
      if (mounted) { setState(() => saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Save failed: $e'))); }
      return false;
    }
  }
  Future<void> back() async {
    if (!dirty) { Navigator.pop(context, 'unchanged'); return; }
    final choice = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      backgroundColor: panel, title: const Text('Unsaved changes'),
      content: Text('${widget.path} has unsaved changes.'),
      actions: [
        GhostButton('Cancel', onTap: () => Navigator.pop(ctx, 'cancel')),
        GhostButton('Discard', onTap: () => Navigator.pop(ctx, 'discard')),
        SignalButton('Save', onTap: () => Navigator.pop(ctx, 'save')),
      ]));
    if (choice == 'discard' && mounted) Navigator.pop(context, 'discarded');
    if (choice == 'save' && await save() && mounted) Navigator.pop(context, 'saved');
  }
  @override
  Widget build(BuildContext context) => PopScope(canPop: false,
    onPopInvokedWithResult: (didPop, _) { if (!didPop) back(); },
    child: Scaffold(backgroundColor: bg,
      appBar: AppBar(backgroundColor: bg, elevation: 0,
        leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: back),
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.path.split('/').last, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          Text(widget.path, style: const TextStyle(color: muted, fontSize: 11, fontFamily: 'monospace')),
        ]),
        actions: [
          if (dirty) const Padding(padding: EdgeInsets.only(right: 8),
              child: Center(child: Text('Unsaved', style: TextStyle(color: amber, fontSize: 12)))),
          Padding(padding: const EdgeInsets.only(right: 12),
            child: SignalButton(saving ? 'Saving…' : 'Save', icon: Icons.save,
                onTap: saving ? null : () async { if (await save() && mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content: Text('Saved. Redeploy or Restart to apply.'))); } })),
        ]),
      body: Padding(padding: const EdgeInsets.all(12),
        child: TextField(controller: c, expands: true, maxLines: null, minLines: null,
          textAlignVertical: TextAlignVertical.top,
          onChanged: (_) => setState(() => dirty = true),
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.45),
          decoration: const InputDecoration(hintText: 'Empty file',
              hintStyle: TextStyle(color: muted), contentPadding: EdgeInsets.all(12))))));
}

class ServiceSettingsTab extends StatefulWidget {
  final Svc svc;
  const ServiceSettingsTab({super.key, required this.svc});
  @override State<ServiceSettingsTab> createState() => _ServiceSettingsTabState();
}
class _ServiceSettingsTabState extends State<ServiceSettingsTab> {
  String filter = ''; bool confirmDelete = false;
  late final nameC = TextEditingController(text: widget.svc.name);
  late final portC = TextEditingController(
      text: '${store.publicPort(widget.svc)}');
  late final cmdC = TextEditingController(text: widget.svc.command);
  late final ngrokC = TextEditingController(text: widget.svc.ngrokToken);
  late final customDomainC =
      TextEditingController(text: widget.svc.customDomain);
  late final cfTokenC =
      TextEditingController(text: widget.svc.cfTunnelToken);
  String netWarning = ''; String netInfo = '';
  bool netSaving = false; bool nameSaving = false;
  late final healthC = TextEditingController(text: widget.svc.health);
  late final memC = TextEditingController(text: '${widget.svc.memLimit}');
  late final dbNameC = TextEditingController(text: widget.svc.dbName);
  late final dbUserC = TextEditingController(text: widget.svc.dbUser);
  late final dbPassC = TextEditingController(text: widget.svc.dbPassword);
  bool show(String s) => filter.isEmpty || s.toLowerCase().contains(filter.toLowerCase());
  @override void initState() {
    super.initState();
    // Tunnel Install buttons need installed status without first
    // visiting the Packages page.
    store.refreshPackages().then((_) { if (mounted) setState(() {}); });
  }
  // Rename has its own Save button beside the name field. The old flow
  // hid renaming inside the Update button at the very bottom of this
  // long Settings list, so it looked like there was no save at all.
  Future<bool> saveName() async {
    final svc = widget.svc;
    final wantedName = nameC.text.trim();
    if (wantedName.isEmpty || wantedName == svc.name) return true;
    setState(() { nameSaving = true; netWarning = ''; });
    final wasRunning = store.running[svc.id] == true;
    final error = await store.renameService(svc, wantedName);
    if (!mounted) return error == null;
    setState(() => nameSaving = false);
    if (error != null) {
      setState(() => netWarning = error);
      return false;
    }
    nameC.text = svc.name;
    if (wasRunning) await store.deploy(svc, 'Renamed');
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          store.tr('Service renamed to ${svc.name}',
              'Nama service diubah menjadi ${svc.name}'))));
      setState(() {});
    }
    return true;
  }
  @override
  Widget build(BuildContext context) {
    final svc = widget.svc;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextField(onChanged: (v) => setState(() => filter = v),
          decoration: const InputDecoration(hintText: 'Filter settings…',
              hintStyle: TextStyle(color: muted))),
      const SizedBox(height: 12),
      if (show('General')) settingsSection('General',
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: TextField(controller: nameC,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'Service name'))),
              const SizedBox(width: 8),
              SignalButton(nameSaving
                      ? store.tr('Saving…', 'Menyimpan…')
                      : store.tr('Save name', 'Simpan nama'),
                  icon: Icons.save,
                  onTap: nameSaving || nameC.text.trim().isEmpty ||
                          nameC.text.trim() == svc.name
                      ? null
                      : saveName),
            ]),
            const Text('Renaming moves /root/apps and /root/data folders '
                'and variable references. Port stays the same.',
                style: TextStyle(color: muted, fontSize: 12)),
            if (netWarning.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 6),
                  child: Text(netWarning,
                      style: const TextStyle(color: red, fontSize: 13))),
            const SizedBox(height: 12),
            const Text('Project', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final project in store.projects)
                InkWell(onTap: () {
                    store.moveService(svc, project);
                    setState(() {});
                  },
                  child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                          color: svc.projectId == project.id ? signal : card,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: line)),
                      child: Text(project.name, style: TextStyle(
                          color: svc.projectId == project.id
                              ? const Color(0xFF171207) : muted,
                          fontSize: 13)))),
            ]),
          ])),
      if (svc.isDatabase && show('Database')) settingsSection('Database',
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${svc.engineLabel} · data in /root/data/${svc.name}',
                style: const TextStyle(color: muted, fontSize: 13)),
            TextField(controller: dbNameC,
                decoration: const InputDecoration(labelText: 'Database name')),
            if (svc.dbEngine != 'sqlite') ...[
              TextField(controller: dbUserC,
                  decoration: const InputDecoration(labelText: 'User')),
              TextField(controller: dbPassC,
                  decoration: const InputDecoration(labelText: 'Password')),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                GhostButton('Regenerate password', onTap: () =>
                    setState(() => dbPassC.text = randomDbPassword())),
                copyValueButton(context, 'Copy DATABASE_URL', store.dbUrl(svc)),
              ]),
              const Text('Password and user changes apply on the next Start/Restart. '
                  'Linked services follow automatically through their variable reference.',
                  style: TextStyle(color: muted, fontSize: 12)),
            ],
          ])),
      if (show('Advanced')) settingsSection('Advanced',
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(svc.isDatabase
                ? 'Start command is generated by RailHost for ${svc.engineLabel} '
                  '(per-service data directory, database/user creation, password apply).'
                : 'Code folder /root/apps/${svc.name} (Explorer edits this). '
                  'Volume /root/data/${svc.name} holds persistent data '
                  '(database files, uploads), see the Volumes page. '
                  'No cloud build.',
                style: const TextStyle(color: muted, fontSize: 13)),
            if (!svc.isDatabase) ...[
              const SizedBox(height: 14),
              TextField(controller: cmdC, decoration: const InputDecoration(labelText: 'Start command')), ],
          ])),
      if (show('Networking')) settingsSection('Networking',
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Service URLs',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 4),
            ServiceLink(svc: svc, fontSize: 13),
            if (svc.tunnelUrl.isNotEmpty) ...[
              const SizedBox(height: 4),
              InkWell(
                onTap: () => engine.invokeMethod(
                    'openUrl', {'url': svc.tunnelUrl}),
                child: Text(svc.tunnelUrl,
                    style: const TextStyle(color: blue, fontSize: 13,
                        fontFamily: 'monospace',
                        decoration: TextDecoration.underline,
                        decorationColor: blue)),
              ),
            ],
            if (svc.customTunnelRunning &&
                svc.customDomain.isNotEmpty) ...[
              const SizedBox(height: 4),
              InkWell(
                onTap: () => engine.invokeMethod('openUrl',
                    {'url': store.customDomainUrl(svc)}),
                child: Text(store.customDomainUrl(svc),
                    style: const TextStyle(color: blue, fontSize: 13,
                        fontFamily: 'monospace',
                        decoration: TextDecoration.underline,
                        decorationColor: blue)),
              ),
            ],
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: TextField(controller: portC,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() {
                        netWarning = ''; netInfo = '';
                      }),
                  decoration: const InputDecoration(
                      labelText: 'Public port'))),
              const SizedBox(width: 8),
              GhostButton('Random port', onTap: () => setState(() {
                    // Candidate only: nothing is applied until the
                    // separate Save port button is tapped.
                    portC.text = '${store.randomFreePort(exclude: svc)}';
                    netWarning = '';
                    netInfo = 'Candidate only — not applied until '
                        'you tap Save port.';
                  })),
              const SizedBox(width: 8),
              SignalButton(netSaving ? 'Saving…' : 'Save port',
                  icon: Icons.save,
                  onTap: netSaving ? null : () async {
                    setState(() {
                      netSaving = true; netWarning = ''; netInfo = '';
                    });
                    final candidate = int.tryParse(portC.text.trim()) ?? -1;
                    final warning =
                        await store.savePublicPort(svc, candidate);
                    if (mounted) setState(() {
                      netSaving = false;
                      netWarning = warning ?? '';
                      netInfo = warning == null
                          ? 'Public port saved: ${store.publicPort(svc)}. '
                              'Internal process port ${svc.port} unchanged.'
                          : '';
                      portC.text = '${store.publicPort(svc)}';
                    });
                  }),
            ]),
            const SizedBox(height: 4),
            Text('This is the address you open. Internal process port '
                '${svc.port} stays as it is.',
                style: const TextStyle(color: muted, fontSize: 12)),
            const SizedBox(height: 10),
            if (netWarning.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 8),
                child: Text(netWarning,
                    style: const TextStyle(color: red, fontSize: 13))),
            if (netInfo.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 8),
                child: Text(netInfo,
                    style: const TextStyle(color: muted, fontSize: 13))),
            const Divider(height: 28, color: line),
            const Text('Tunnel (public address)',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const Text('Opens this service to the internet. Anyone who knows '
                'the address can open it. Do not tunnel a database carelessly.',
                style: TextStyle(color: amber, fontSize: 12)),
            const SizedBox(height: 8),
            const Text('Tunnel tools install once into Ubuntu (also in '
                'Packages > Tools). They are not bundled in the APK, so '
                'the download stays small and versions stay current.',
                style: TextStyle(color: muted, fontSize: 12)),
            const SizedBox(height: 4),
            for (final e in Store.tunnelChoices.entries)
              Builder(builder: (context) {
                final pkg = store.tunnelPackage(e.key);
                final installed = store.tunnelInstalled(e.key);
                final busy = pkg != null && store.pkgBusy.contains(pkg.name);
                return Padding(padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(children: [
                    Expanded(child: InkWell(onTap: () {
                          svc.tunnelChoice = e.key; store.save(); setState(() {});
                        },
                      child: Row(children: [
                        Icon(svc.tunnelChoice == e.key
                            ? Icons.radio_button_checked : Icons.radio_button_off,
                            color: svc.tunnelChoice == e.key ? signal : muted, size: 18),
                        const SizedBox(width: 8),
                        Expanded(child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(e.value, style: const TextStyle(fontSize: 13)),
                              Text(busy
                                      ? 'Installing…'
                                      : installed
                                          ? 'Installed · ${store.pkgStatus[pkg!.name]}'
                                          : 'Not installed yet',
                                  style: TextStyle(
                                      color: installed ? green : muted,
                                      fontSize: 11)),
                            ])),
                      ]))),
                    const SizedBox(width: 8),
                    if (pkg != null && !installed)
                      GhostButton(busy ? 'Installing…' : 'Install',
                          onTap: busy || !store.installed ? null : () async {
                            await store.installPackage(pkg);
                            if (mounted) setState(() {});
                          }),
                  ]));
              }),
            if (svc.tunnelChoice == 'ngrok')
              TextField(controller: ngrokC, obscureText: true,
                  onChanged: (v) { svc.ngrokToken = v.trim(); store.save(); },
                  decoration: const InputDecoration(
                      labelText: 'ngrok authtoken (your own account)')),
            const SizedBox(height: 8),
            if (svc.tunnelUrl.isNotEmpty) ...[
              InkWell(
                onTap: () => engine.invokeMethod('openUrl', {'url': svc.tunnelUrl}),
                child: Text(svc.tunnelUrl,
                    style: const TextStyle(color: blue, fontSize: 13,
                        fontFamily: 'monospace',
                        decoration: TextDecoration.underline))),
              const SizedBox(height: 8),
            ],
            if ((store.tunnelStatus[svc.id] ?? '').isNotEmpty) ...[
              Row(children: [
                if (store.tunnelBusy.contains(svc.id)) ...[
                  const SizedBox(width: 14, height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 8),
                ],
                Expanded(child: Text(store.tunnelStatus[svc.id]!,
                    style: const TextStyle(color: muted, fontSize: 12))),
              ]),
              const SizedBox(height: 6),
            ],
            if ((store.tunnelLog[svc.id] ?? []).isNotEmpty) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: bg,
                    border: Border.all(color: line),
                    borderRadius: BorderRadius.circular(4)),
                child: SelectableText(
                    store.tunnelLog[svc.id]!.join('\n'),
                    style: const TextStyle(fontFamily: 'monospace',
                        fontSize: 11, color: muted)),
              ),
              const SizedBox(height: 8),
            ],
            if ((store.tunnelError[svc.id] ?? '').isNotEmpty) ...[
              SelectableText(store.tunnelError[svc.id]!,
                  style: const TextStyle(color: red, fontSize: 12)),
              const SizedBox(height: 8),
            ],
            Row(children: [
              if (svc.tunnelUrl.isEmpty)
                SignalButton(store.tunnelBusy.contains(svc.id)
                        ? 'Opening tunnel…'
                        : (store.tunnelError.containsKey(svc.id)
                            ? 'Retry tunnel' : 'Start tunnel'),
                    icon: Icons.public,
                    onTap: store.tunnelBusy.contains(svc.id) ? null : () async {
                      if (svc.tunnelChoice == 'ngrok' &&
                          svc.ngrokToken.isEmpty) {
                        setState(() => netWarning =
                            'ngrok needs your authtoken first, or pick a no-login tunnel.');
                        return;
                      }
                      setState(() {});
                      await store.startTunnel(svc);
                      if (mounted) setState(() {});
                    })
              else
                GhostButton('Stop tunnel', color: red, onTap: () async {
                  await store.stopTunnel(svc);
                  if (mounted) setState(() {});
                }),
              if (store.tunnelBusy.contains(svc.id)) ...[
                const SizedBox(width: 8),
                GhostButton('Cancel', color: red, onTap: () {
                  store.cancelTunnel(svc);
                  setState(() {});
                }),
              ],
            ]),
            const Divider(height: 28, color: line),
            const Text('Custom domain (domain sendiri)',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            Text(store.tr(
                'A phone sits behind '
                'NAT/CGNAT, so DNS alone cannot reach it. A Cloudflare '
                'named tunnel is the bridge: cloudflared dials out to '
                'Cloudflare and your hostname is routed back through '
                'that connection.',
                'HP berada di '
                'belakang NAT/CGNAT, jadi DNS saja tidak bisa '
                'menjangkaunya. Cloudflare named tunnel adalah '
                'jembatannya: cloudflared menyambung keluar ke '
                'Cloudflare dan hostname kamu diarahkan kembali lewat '
                'sambungan itu.'),
                style: const TextStyle(color: muted, fontSize: 12)),
            const SizedBox(height: 6),
            Text('Panduan Cloudflare:\n'
                '1. Domain kamu harus memakai DNS Cloudflare '
                '(nameserver diarahkan ke Cloudflare).\n'
                '2. Buka dashboard Cloudflare > Zero Trust > '
                'Networks > Tunnels > Create a tunnel > Cloudflared, '
                'beri nama, misalnya railhost.\n'
                '3. Di halaman install, salin token tunnel-nya saja '
                '(teks panjang sesudah --token). Jangan kirim token '
                'ke chat; tempel langsung di kolom token di bawah.\n'
                '4. Lanjut ke Public Hostnames > Add a public '
                'hostname: isi hostname yang sama dengan kolom di '
                'bawah, Service type HTTP, URL '
                'localhost:${store.publicPort(svc)}.\n'
                '5. Simpan di Cloudflare, lalu di sini Save custom '
                'domain dan Start custom domain. Service harus '
                'Online dulu.',
                style: const TextStyle(color: muted, fontSize: 12)),
            const SizedBox(height: 10),
            TextField(controller: customDomainC,
                keyboardType: TextInputType.url,
                onChanged: (_) => setState(() {
                      netWarning = ''; netInfo = '';
                    }),
                decoration: const InputDecoration(
                    labelText: 'Custom domain hostname',
                    hintText: 'app.example.com')),
            const SizedBox(height: 8),
            TextField(controller: cfTokenC, obscureText: true,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                    labelText: 'Cloudflare Tunnel token (rahasia)',
                    hintText: 'Tempel token dari dashboard Cloudflare')),
            const Text('Token hanya disimpan di penyimpanan pribadi '
                'aplikasi di HP ini, disembunyikan di layar, dan '
                'tidak pernah ditulis ke log.',
                style: TextStyle(color: muted, fontSize: 12)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              SignalButton('Save custom domain', icon: Icons.save,
                  onTap: () async {
                    final warning = store.customDomainWarning(
                        svc, customDomainC.text);
                    if (warning != null) {
                      setState(() => netWarning = warning);
                      return;
                    }
                    svc.customDomain =
                        normalizeCustomDomain(customDomainC.text);
                    svc.cfTunnelToken = cfTokenC.text.trim();
                    customDomainC.text = svc.customDomain;
                    await store.save();
                    if (mounted) setState(() {
                      netWarning = '';
                      netInfo = svc.customDomain.isEmpty
                          ? 'Custom domain dihapus.'
                          : 'Custom domain tersimpan: '
                              '${store.customDomainUrl(svc)} -> '
                              'http://localhost:${store.publicPort(svc)}';
                    });
                  }),
              if (!svc.customTunnelRunning &&
                  !store.customBusy.contains(svc.id))
                SignalButton('Start custom domain', icon: Icons.public,
                    onTap: () async {
                      final warning = store.customDomainWarning(
                          svc, customDomainC.text);
                      if (warning != null) {
                        setState(() => netWarning = warning);
                        return;
                      }
                      svc.customDomain =
                          normalizeCustomDomain(customDomainC.text);
                      svc.cfTunnelToken = cfTokenC.text.trim();
                      customDomainC.text = svc.customDomain;
                      await store.save();
                      setState(() {});
                      await store.startCustomDomain(svc);
                      if (mounted) setState(() {});
                    })
              else
                GhostButton('Stop custom domain', color: red,
                    onTap: () async {
                      await store.stopCustomDomain(svc);
                      if (mounted) setState(() {});
                    }),
              if (svc.customDomain.isNotEmpty)
                GhostButton('Verify', onTap: () async {
                  final result = await store.verifyCustomDomain(svc);
                  if (mounted) setState(() => netInfo = result);
                }),
            ]),
            if (svc.customTunnelRunning &&
                svc.customDomain.isNotEmpty) ...[
              const SizedBox(height: 8),
              InkWell(
                onTap: () => engine.invokeMethod('openUrl',
                    {'url': store.customDomainUrl(svc)}),
                child: Text(store.customDomainUrl(svc),
                    style: const TextStyle(color: blue, fontSize: 13,
                        fontFamily: 'monospace',
                        decoration: TextDecoration.underline)),
              ),
            ],
            if ((store.customStatus[svc.id] ?? '').isNotEmpty) ...[
              const SizedBox(height: 8),
              Row(children: [
                if (store.customBusy.contains(svc.id)) ...[
                  const SizedBox(width: 14, height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 8),
                ],
                Expanded(child: Text(store.customStatus[svc.id]!,
                    style: const TextStyle(color: muted, fontSize: 12))),
              ]),
            ],
            if ((store.customLog[svc.id] ?? []).isNotEmpty) ...[
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: bg,
                    border: Border.all(color: line),
                    borderRadius: BorderRadius.circular(4)),
                child: SelectableText(
                    store.customLog[svc.id]!.join('\n'),
                    style: const TextStyle(fontFamily: 'monospace',
                        fontSize: 11, color: muted)),
              ),
            ],
            if ((store.customError[svc.id] ?? '').isNotEmpty) ...[
              const SizedBox(height: 8),
              SelectableText(store.customError[svc.id]!,
                  style: const TextStyle(color: red, fontSize: 12)),
            ],
          ])),
      if (show('Limits')) settingsSection('Limits',
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: memC, keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Memory limit MB (0 = none)')),
            const Text('Enforced: RSS of the service process tree is checked '
                'every few seconds; over the limit twice in a row stops the '
                'service (restart policy then applies). 0 = no limit. '
                'One instance on this phone. Regions and replicas are '
                'cloud features and are omitted.',
                style: TextStyle(color: muted, fontSize: 12)),
          ])),
      if (show('Deploy')) settingsSection('Deploy',
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: healthC,
                decoration: const InputDecoration(labelText: 'Healthcheck path')),
            const Text('Healthcheck is probed at deploy and then every few '
                'seconds while running. A custom path must answer 2xx/3xx; '
                'the default / only needs the app to answer. Three failed '
                'checks stop the service. Restart policy: On failure '
                'restarts crashes (not clean exits, not deliberate Stop), '
                'Always also restarts clean exits, Never never restarts. '
                'Max 5 attempts with backoff, while RailHost is running.'),
            const Text('.env and Variables always stay in sync. If only '
                '.env.example exists it is copied to .env; if neither exists, '
                '.env is generated when you create a variable.',
                style: TextStyle(color: muted, fontSize: 12)),
            const SizedBox(height: 8),
            Row(children: [
              for (final r in ['On failure', 'Never', 'Always'])
                Padding(padding: const EdgeInsets.only(right: 6),
                  child: InkWell(onTap: () { svc.restart = r; store.save(); setState(() {}); },
                    child: Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                        decoration: BoxDecoration(
                            color: svc.restart == r ? const Color(0xFF2E2A1E) : Colors.transparent,
                            borderRadius: BorderRadius.circular(6)),
                        child: Text(r, style: TextStyle(
                            color: svc.restart == r ? Colors.white : muted, fontSize: 12))))),
            ]),
          ])),
      SignalButton(store.tr('Save settings', 'Simpan pengaturan'),
          icon: Icons.save, onTap: () async {
        if (!await saveName()) return;
        // Port has its own Save button in Networking; a candidate
        // typed there is never applied here.
        if (svc.isDatabase) {
          svc.dbName = sqlSafeName(dbNameC.text).isEmpty ? svc.dbName : sqlSafeName(dbNameC.text);
          svc.dbUser = sqlSafeName(dbUserC.text).isEmpty ? svc.dbUser : sqlSafeName(dbUserC.text);
          if (dbPassC.text.isNotEmpty) svc.dbPassword = dbPassC.text;
          store.normalizeDatabase(svc, refreshVars: true);
        } else {
          svc.command = cmdC.text;
        }
        svc.health = normalizeHealthPath(healthC.text);
        healthC.text = svc.health;
        svc.memLimit = (int.tryParse(memC.text) ?? 0).clamp(0, 1 << 30);
        memC.text = '${svc.memLimit}';
        store.log('Updated ${svc.name} settings');
        await store.save(); if (mounted) setState(() {});
      }),
      const SizedBox(height: 18),
      Container(width: double.infinity, padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(border: Border.all(color: red),
            borderRadius: BorderRadius.circular(6)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Delete service', style: TextStyle(color: red, fontWeight: FontWeight.w600)),
          Text('Stops the service and deletes everything it owns: process, '
              'tunnel, /root/apps/${svc.name} (including .env), '
              '/root/data/${svc.name} and deployments. '
              'This cannot be undone.',
              style: TextStyle(color: muted, fontSize: 13)),
          const SizedBox(height: 8),
          if (!confirmDelete)
            GhostButton('Delete', color: red, onTap: () => setState(() => confirmDelete = true))
          else
            SignalButton('Tap again to delete ${svc.name}', onTap: () async {
              final error = await store.deleteService(svc);
              if (!context.mounted) return;
              if (error != null) {
                ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(error)));
              } else {
                Navigator.pop(context);
              }
            }),
        ])),
    ]);
  }
}

Future<void> importNew(BuildContext ctx, String method) async {
  if (!store.installed) {
    ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(
        content: Text('Install Ubuntu first, then import your project folder.')));
    return;
  }
  final messenger = ScaffoldMessenger.of(ctx);
  final label = switch (method) {
    'importFolder' => 'Import folder',
    'importZip' => 'Import ZIP',
    _ => 'Import files',
  };
  Navigator.pop(ctx); // close New service; progress banner takes over
  store.startImport(label);
  try {
    final r = await engine.invokeMethod(method, <String, dynamic>{
        'knownServices': store.services.map((x) => x.name).toList()});
    if (r == null) { store.finishImport(); return; } // picker cancelled
    store.finishImport();
    final svc = store.addImported(Map<dynamic, dynamic>.from(r));
    messenger.showSnackBar(SnackBar(content: Text(
        'Imported ${svc.name} as ${svc.kind} on port ${svc.port}. Deploying…')));
    await store.deploy(svc, 'Imported project');
  } catch (e) {
    final msg = e.toString().contains('Import cancelled')
        ? 'Import cancelled. The half-copied folder was removed.'
        : 'Import failed: $e';
    store.finishImport(msg);
    messenger.showSnackBar(SnackBar(content: Text(msg)));
  }
}

void showNewService(BuildContext context) {
  final nameC = TextEditingController();
  String kind = 'Static';
  const commands = {
    'PHP': 'php -S 0.0.0.0:\$PORT',
    'Node.js': 'node server.js',
    'Python': 'python3 app.py',
    'Static': 'python3 -m http.server \$PORT --bind 0.0.0.0',
    'Go': 'go run .',
  };
  bool requireUbuntu(BuildContext ctx) {
    if (store.installed) return true;
    ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(
        content: Text('Install Ubuntu first, then create a service.')));
    return false;
  }
  void createDatabase(BuildContext ctx, String engine) {
    if (!requireUbuntu(ctx)) return;
    final svc = store.createDatabase(engine);
    Navigator.pop(ctx);
    showServiceSheet(context, svc);
    store.deploy(svc, 'Created database');
  }
  void createTemplate(BuildContext ctx, Template t) {
    if (!requireUbuntu(ctx)) return;
    final svc = addFromTemplate(t);
    if (svc == null) return;
    Navigator.pop(ctx);
    // Open the service so scaffold/install progress shows in its
    // deployment log while the first deploy runs.
    showServiceSheet(context, svc);
    store.deploy(svc, 'Template: ${t.name}');
  }
  Widget sectionTitle(String text) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 4),
      child: Align(alignment: Alignment.centerLeft,
          child: Text(text, style: const TextStyle(
              fontSize: 15, fontWeight: FontWeight.w700))));
  Widget choiceRow(String title, String desc, String button,
      VoidCallback onTap) =>
      Padding(padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(desc, style: const TextStyle(color: muted, fontSize: 12)),
            ])),
            const SizedBox(width: 8),
            SignalButton(button, onTap: onTap),
          ]));
  showDialog(context: context, builder: (ctx) => StatefulBuilder(
    builder: (ctx, setState) => AlertDialog(
      backgroundColor: panel, title: const Text('New service'),
      content: SizedBox(width: double.maxFinite,
        child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min, children: [
          const Align(alignment: Alignment.centerLeft,
              child: Text('Import your project folder, ZIP, or files. RailHost copies it into Ubuntu, detects PHP / Node.js / Python / static, and deploys it.',
                  style: TextStyle(color: muted, fontSize: 13))),
          const SizedBox(height: 10),
          Align(alignment: Alignment.centerLeft,
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                SignalButton('Select project folder', icon: Icons.folder_open,
                    onTap: () => importNew(ctx, 'importFolder')),
                GhostButton('Import ZIP', onTap: () => importNew(ctx, 'importZip')),
                GhostButton('Select files', onTap: () => importNew(ctx, 'importFiles')),
              ])),
          sectionTitle('Database'),
          const Align(alignment: Alignment.centerLeft,
              child: Text('Created with connection Variables set. Link it from an app service Variables.',
                  style: TextStyle(color: muted, fontSize: 12))),
          for (final (name, engine, desc) in databaseChoices)
            choiceRow(name, desc, 'Create',
                () => createDatabase(ctx, engine)),
          sectionTitle('Templates'),
          const Align(alignment: Alignment.centerLeft,
              child: Text('Scaffold, dependencies, and Variables are set up on first deploy. Progress shows in the deployment log.',
                  style: TextStyle(color: muted, fontSize: 12))),
          for (final t in frameworkTemplates)
            choiceRow(t.name, t.desc, 'Create',
                () => createTemplate(ctx, t)),
          sectionTitle(store.tr('Create empty', 'Buat kosong')),
          TextField(controller: nameC,
              decoration: InputDecoration(labelText: store.tr('Service name', 'Nama service'))),
          const SizedBox(height: 10),
          Align(alignment: Alignment.centerLeft,
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                for (final k in ['PHP', 'Node.js', 'Python', 'Go', 'Static'])
                  InkWell(onTap: () => setState(() => kind = k),
                    child: Container(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                            color: kind == k ? signal : card,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: line)),
                        child: Text(k, style: TextStyle(
                            color: kind == k ? const Color(0xFF171207) : muted, fontSize: 13)))),
              ])),
          const Padding(padding: EdgeInsets.only(top: 10),
              child: Align(alignment: Alignment.centerLeft,
                  child: Text('Port is chosen randomly. Start command can be changed later in Settings > Advanced.',
                      style: TextStyle(color: muted, fontSize: 12)))),
        ]))),
      actions: [
        GhostButton('Cancel', onTap: () => Navigator.pop(ctx)),
        SignalButton('Create empty', onTap: () {
          if (nameC.text.trim().isEmpty) return;
          final name = store.uniqueServiceName(nameC.text);
          final created = Svc('s${DateTime.now().millisecondsSinceEpoch}', name, kind,
              store.randomFreePort(), commands[kind]!,
              projectId: store.activeProject.id);
          store.services.add(created);
          store.ensureProxyPort(created);
          store.log('Created $name'); store.save();
          Navigator.pop(ctx);
        }),
      ])));
}

void showPalette(BuildContext context, void Function(int) go) {
  String query = '';
  showDialog(context: context, builder: (ctx) => StatefulBuilder(
    builder: (ctx, setState) => AlertDialog(
      backgroundColor: panel, title: const Text('Command palette'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        TextField(onChanged: (v) => setState(() => query = v),
            decoration: const InputDecoration(hintText: 'Search services, pages, actions…',
                hintStyle: TextStyle(color: muted))),
        const SizedBox(height: 10),
        const Text('SERVICES', style: TextStyle(color: muted, fontSize: 11, fontWeight: FontWeight.bold)),
        for (final s in store.services.where((s) => s.name.toLowerCase().contains(query.toLowerCase())))
          InkWell(onTap: () { Navigator.pop(ctx); showServiceSheet(context, s); },
            child: Padding(padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(children: [
                Icon(kindIcon(s.kind), color: signal, size: 18), const SizedBox(width: 8),
                Text(s.name), const Spacer(), StatusDot(store.running[s.id] == true),
              ]))),
        const Padding(padding: EdgeInsets.only(top: 10),
            child: Text('NAVIGATION', style: TextStyle(
                color: muted, fontSize: 11, fontWeight: FontWeight.bold))),
        for (final (i, name) in pageNames.indexed)
          if (name.toLowerCase().contains(query.toLowerCase()))
            InkWell(onTap: () { Navigator.pop(ctx); go(i); },
              child: Padding(padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  Icon(pageIcons[i], color: signal, size: 18),
                  const SizedBox(width: 8), Text(name),
                ]))),
      ])),
      actions: [GhostButton('Close', onTap: () => Navigator.pop(ctx))],
    )));
}

void showProjectSettings(BuildContext context) {
  store.scanOrphans();
  String section = 'General';
  final nameC = TextEditingController(text: store.projectName);
  final descC = TextEditingController(text: store.projectDesc);
  final envC = TextEditingController(text: store.environment);
  final varNameC = TextEditingController();
  final varValueC = TextEditingController();
  Future<bool> confirm(BuildContext ctx, String title, String body) async =>
      await showDialog<bool>(context: ctx, builder: (_) => AlertDialog(
            backgroundColor: panel, title: Text(title), content: Text(body),
            actions: [
              GhostButton('Cancel', onTap: () => Navigator.pop(ctx, false)),
              SignalButton('Yes, continue',
                  onTap: () => Navigator.pop(ctx, true)),
            ])) ??
      false;
  showModalBottomSheet(context: context, isScrollControlled: true,
      backgroundColor: panel, builder: (ctx) =>
      StatefulBuilder(builder: (ctx, setState) {
    final online =
        store.projectServices.where((s) => store.running[s.id] == true).length;
    Widget general() => Column(children: [
          settingsSection('Project Info', Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: nameC,
                decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 8),
            TextField(controller: descC,
                decoration: const InputDecoration(
                    labelText: 'Description (optional)')),
            const SizedBox(height: 8),
            TextField(controller: envC,
                decoration: const InputDecoration(labelText: 'Environment')),
            const SizedBox(height: 8),
            Row(children: [
              const Expanded(child: Text('Favorite (star on Projects)')),
              Switch(value: store.favorite, activeColor: signal,
                  onChanged: (v) => setState(() => store.favorite = v)),
            ]),
            const SizedBox(height: 8),
            SignalButton('Update', onTap: () {
              store.projectName = nameC.text.trim().isEmpty
                  ? store.projectName : nameC.text.trim();
              store.projectDesc = descC.text.trim();
              store.environment =
                  envC.text.trim().isEmpty ? 'production' : envC.text.trim();
              store.log('Project settings updated');
              store.save();
              setState(() {});
            }),
          ])),
          settingsSection('Summary', Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${store.projectServices.length} services · $online online · '
                '${store.deployments.where((d) => store.projectServices.any((s) => s.id == d.svcId)).length} deployments',
                style: const TextStyle(fontSize: 13)),
            Text('Environment: ${store.environment} · this phone only, '
                'no cloud, no billing.',
                style: const TextStyle(color: muted, fontSize: 12)),
            if (store.projectDesc.isNotEmpty)
              Text(store.projectDesc,
                  style: const TextStyle(color: muted, fontSize: 12)),
          ])),
        ]);
    Widget services() => Column(children: [
          settingsSection('Services', Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (store.projectServices.isEmpty)
              const Text('No services yet.',
                  style: TextStyle(color: muted, fontSize: 13)),
            for (final svc in store.projectServices)
              Padding(padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    Icon(kindIcon(svc.kind), color: signal, size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(svc.name,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text('${svc.displayKind} · port ${svc.port}',
                          style: const TextStyle(color: muted, fontSize: 11)),
                    ])),
                    StatusDot(store.running[svc.id] == true),
                    IconButton(tooltip: 'Deploy / restart',
                        icon: const Icon(Icons.play_arrow, color: green, size: 20),
                        onPressed: () async {
                          await store.deploy(svc, 'Restart from Project Settings');
                          setState(() {});
                        }),
                    IconButton(tooltip: 'Stop',
                        icon: const Icon(Icons.stop, color: amber, size: 20),
                        onPressed: () async {
                          await store.stop(svc);
                          setState(() {});
                        }),
                    IconButton(tooltip: 'Open',
                        icon: const Icon(Icons.open_in_new, color: muted, size: 18),
                        onPressed: () => showServiceSheet(context, svc)),
                    IconButton(tooltip: 'Delete service',
                        icon: const Icon(Icons.delete_outline, color: red, size: 20),
                        onPressed: () async {
                          if (await confirm(ctx, 'Delete ${svc.name}?',
                              'The service, its process, tunnel, files in '
                              '/root/apps/${svc.name}, data in '
                              '/root/data/${svc.name} '
                              'are deleted completely.')) {
                            await store.deleteService(svc);
                            setState(() {});
                          }
                        }),
                  ])),
          ])),
          if (store.orphanFolders.isNotEmpty)
            settingsSection('Orphan folders', Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Folders left in Ubuntu by an older delete. They '
                  'belong to no service and block re-importing a project '
                  'with the same name (my-app, my-app-2, my-app-3). '
                  'Deleting one removes only that folder and its data; '
                  'active services are never touched.',
                  style: TextStyle(color: amber, fontSize: 12)),
              const SizedBox(height: 8),
              for (final o in store.orphanFolders)
                Padding(padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(children: [
                      const Icon(Icons.folder_off, color: amber, size: 18),
                      const SizedBox(width: 8),
                      Expanded(child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text('${o['name']}',
                            style: const TextStyle(
                                fontWeight: FontWeight.w600)),
                        Text('${o['appPath']} · ${o['dataPath']}'
                            '${o['running'] == true ? ' · process running' : ''}',
                            style: const TextStyle(
                                color: muted, fontSize: 11,
                                fontFamily: 'monospace')),
                      ])),
                      IconButton(tooltip: 'Delete orphan folder',
                          icon: const Icon(Icons.delete_outline,
                              color: red, size: 20),
                          onPressed: () async {
                            if (await confirm(ctx,
                                'Delete orphan ${o['name']}?',
                                '${o['appPath']} and ${o['dataPath']} are '
                                'deleted from Ubuntu. No service uses them.')) {
                              await store.cleanupOrphans(['${o['name']}']);
                              setState(() {});
                            }
                          }),
                    ])),
              const SizedBox(height: 8),
              GhostButton('Clean all orphan folders', color: amber,
                  onTap: () async {
                if (await confirm(ctx, 'Clean all orphan folders?',
                    'Folders and data of '
                    '${store.orphanFolders.map((o) => o['name']).join(', ')} '
                    'are deleted. Active services are not touched.')) {
                  await store.cleanupOrphans();
                  setState(() {});
                }
              }),
            ])),
          settingsSection('Services in this project', Wrap(spacing: 8, children: [
            SignalButton('Deploy all', onTap: () async {
              for (final svc in store.projectServices.toList()) {
                await store.deploy(svc, 'Deploy all');
              }
              setState(() {});
            }),
            GhostButton('Stop all', onTap: () async {
              for (final svc in store.projectServices.toList()) {
                await store.stop(svc);
              }
              setState(() {});
            }),
          ])),
        ]);
    Widget variables() => Column(children: [
          settingsSection('Shared Variables', Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Shared by every service in this project. A service '
                'variable with the same name wins. Changes apply on the '
                'next deploy of each service.',
                style: TextStyle(color: muted, fontSize: 12)),
            const SizedBox(height: 8),
            if (store.sharedVars.isEmpty)
              const Text('No shared variables yet.',
                  style: TextStyle(color: muted, fontSize: 13)),
            for (final e in store.sharedVars.entries)
              Padding(padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(children: [
                    Expanded(child: Text(e.key,
                        style: const TextStyle(fontFamily: 'monospace',
                            fontSize: 13, fontWeight: FontWeight.w600))),
                    Expanded(child: Text(e.value,
                        style: const TextStyle(color: muted, fontSize: 12,
                            fontFamily: 'monospace'),
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
                    IconButton(tooltip: 'Delete',
                        icon: const Icon(Icons.delete_outline, color: red, size: 19),
                        onPressed: () async {
                          final ok = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                    backgroundColor: panel,
                                    title: Text('Delete shared ${e.key}?'),
                                    content: const Text(
                                        'Every service in this project '
                                        'loses this variable on its next '
                                        'deploy.'),
                                    actions: [
                                      GhostButton('Cancel',
                                          onTap: () =>
                                              Navigator.pop(ctx, false)),
                                      SignalButton('Delete',
                                          onTap: () =>
                                              Navigator.pop(ctx, true)),
                                    ]));
                          if (ok != true) return;
                          store.sharedVars.remove(e.key);
                          store.log('Shared variable ${e.key} deleted');
                          store.save();
                          setState(() {});
                        }),
                  ])),
            const SizedBox(height: 8),
            TextField(controller: varNameC,
                decoration: const InputDecoration(
                    labelText: 'Variable name', hintText: 'API_KEY')),
            const SizedBox(height: 8),
            TextField(controller: varValueC,
                decoration: const InputDecoration(labelText: 'Value')),
            const SizedBox(height: 8),
            SignalButton('Add shared variable', icon: Icons.add, onTap: () {
              final name = varNameC.text.trim().toUpperCase()
                  .replaceAll(RegExp(r'[^A-Z0-9_]'), '_');
              if (name.isEmpty) return;
              store.sharedVars[name] = varValueC.text;
              store.log('Shared variable $name set');
              store.save();
              varNameC.clear(); varValueC.clear();
              setState(() {});
            }),
          ])),
        ]);
    Widget activity() => settingsSection('Activity', Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('${store.activity.length} entries',
                  style: const TextStyle(color: muted, fontSize: 12))),
              GhostButton('Copy', onTap: () => Clipboard.setData(ClipboardData(
                  text: store.activity
                      .map((e) => e.split('|').skip(1).join('|')).join('\n')))),
              const SizedBox(width: 8),
              GhostButton('Clear', onTap: () async {
                if (await confirm(ctx, 'Clear activity?',
                    'The activity list is emptied. Services keep running.')) {
                  store.activity.clear();
                  store.save();
                  setState(() {});
                }
              }),
            ]),
            const SizedBox(height: 8),
            if (store.activity.isEmpty)
              const Text('No activity yet.',
                  style: TextStyle(color: muted, fontSize: 13)),
            for (final e in store.activity.take(50))
              Padding(padding: const EdgeInsets.symmetric(vertical: 2),
                  child: SelectableText(e.split('|').skip(1).join('|'),
                      style: const TextStyle(color: muted, fontSize: 12))),
          ]));
    Widget danger() => Container(width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(border: Border.all(color: red),
            borderRadius: BorderRadius.circular(6)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Danger zone',
              style: TextStyle(color: red, fontWeight: FontWeight.w600)),
          const Text('Deleting the project deletes all its services '
              'completely: processes, tunnels, project files, data, '
              'and deployments.',
              style: TextStyle(color: muted, fontSize: 13)),
          if (store.orphanFolders.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Orphan folders found: '
                '${store.orphanFolders.map((o) => o['name']).join(', ')}. '
                'These belong to no service (left by an older delete) and '
                'block re-importing a project with the same name.',
                style: const TextStyle(color: amber, fontSize: 13)),
            const SizedBox(height: 8),
            GhostButton('Clean orphan folders', color: amber, onTap: () async {
              if (await confirm(ctx, 'Clean orphan folders?',
                  'Folders and data of '
                  '${store.orphanFolders.map((o) => o['name']).join(', ')} '
                  'are deleted from Ubuntu. Services are not touched.')) {
                await store.cleanupOrphans();
                setState(() {});
              }
            }),
          ],
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            GhostButton('Stop all services', onTap: () async {
              for (final svc in store.projectServices.toList()) {
                await store.stop(svc);
              }
              setState(() {});
            }),
            SignalButton('Delete project', onTap: () async {
              final project = store.activeProject;
              if (await confirm(ctx, 'Delete ${project.name}?',
                  'Its ${store.projectServices.length} services are stopped '
                  'and removed completely. Other projects are not touched.')) {
                await store.deleteProject(project);
                nameC.text = store.projectName;
                descC.text = store.projectDesc;
                setState(() => section = 'General');
              }
            }),
          ]),
        ]));
    return SizedBox(
      height: MediaQuery.of(ctx).size.height * 0.9,
      child: Padding(padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Project Settings',
              style: TextStyle(fontSize: 23, fontWeight: FontWeight.w700, letterSpacing: -0.5)),
          SingleChildScrollView(scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(children: [
              for (final s in ['General', 'Services', 'Variables', 'Usage',
                  'Observability', 'Activity', 'Danger'])
                Padding(padding: const EdgeInsets.only(right: 6),
                  child: InkWell(onTap: () => setState(() => section = s),
                    child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                            color: section == s
                                ? const Color(0xFF2E2A1E) : Colors.transparent,
                            borderRadius: BorderRadius.circular(8)),
                        child: Text(s, style: TextStyle(
                            color: section == s ? Colors.white : muted,
                            fontSize: 13))))),
            ])),
          Expanded(child: SingleChildScrollView(child: switch (section) {
            'General' => general(),
            'Services' => services(),
            'Variables' => variables(),
            'Usage' => const SizedBox(height: 520, child: UsagePage()),
            'Observability' =>
              const SizedBox(height: 520, child: ObservabilityPage()),
            'Activity' => activity(),
            _ => danger(),
          })),
        ])));
  }));
}
