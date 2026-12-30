import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'live.dart';
import 'new_scene.dart';
import 'service.dart';
import 'ui.dart';
import 'viewer.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Let the ambient light run under the system bars.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const Studio());
}

class Studio extends StatelessWidget {
  const Studio({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'MeshroomCapture_App',
    debugShowCheckedModeBanner: false,
    theme: studioTheme(Brightness.light),
    darkTheme: studioTheme(Brightness.dark),
    // One shared backdrop read for every glass surface on screen.
    builder: (_, child) => BackdropGroup(child: child!),
    home: const Library(),
  );
}

class Library extends StatefulWidget {
  const Library({super.key});
  @override
  State<Library> createState() => _LibraryState();
}

class _LibraryState extends State<Library> {
  StudioApi? api;
  List<Map<String, dynamic>> scenes = [], saved = [];
  final previews = <String, Preview>{};
  int tab = 0;
  String? problem;
  bool fetching = false;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    restore();
  }

  @override
  void dispose() {
    timer?.cancel();
    api?.client.close();
    super.dispose();
  }

  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    final origin = prefs.getString('origin');
    if (origin == null || !mounted || api != null) return;
    setState(() => api = StudioApi(origin, ''));
    await refresh();
  }

  /// Polls quickly only while a reconstruction is moving.
  void schedule() {
    timer?.cancel();
    final moving = scenes.any((s) => pipeline.contains(s['stage']));
    timer = Timer(Duration(seconds: moving ? 4 : 20), refresh);
  }

  Future<void> refresh() async {
    final a = api;
    if (a == null || fetching) return;
    fetching = true;
    try {
      final files = await a.offline();
      if (!mounted || api != a) return;
      setState(() => saved = files);
      if (a.connected) {
        final list = List<Map<String, dynamic>>.from(await a.json('GET', ''));
        if (mounted && api == a) {
          setState(() {
            scenes = list;
            problem = null;
          });
        }
        for (final s in list) {
          final rev = s['preview'] as int? ?? 0;
          if (rev == 0 || (previews[s['id']]?.rev ?? 0) >= rev) continue;
          final p = await a.preview(s['id'], rev);
          if (mounted && api == a) setState(() => previews[s['id']] = p);
        }
      }
    } catch (e) {
      if (mounted && api == a) setState(() => problem = explain(e));
    } finally {
      fetching = false;
      if (mounted && api == a && a.connected) schedule();
    }
  }

  Future<void> connect() async {
    final result = await showGlassSheet<StudioApi>(
      context,
      (_) => ConnectSheet(origin: api?.origin),
    );
    if (result == null) return;
    if (!mounted) return result.client.close();
    api?.client.close();
    setState(() {
      api = result;
      scenes = [];
      saved = [];
      problem = null;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('origin', result.origin);
    if (mounted) say('Verbunden mit ${result.host}');
    await refresh();
  }

  void say(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  Future<void> create() async {
    if (api?.connected != true) await connect();
    if (!mounted || api?.connected != true) return;
    final name = await Navigator.push<String>(
      context,
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => NewScene(api!)),
    );
    if (name != null && mounted) say('„$name“ wurde übermittelt und erscheint nach Abschluss unter „Abgeschlossen“.');
    await refresh();
  }

  Future<void> attempt(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) say(explain(e));
    }
    await refresh();
  }

  Future<bool> confirm(
    String title,
    String body,
    String action, {
    String keep = 'Abbrechen',
  }) async {
    final c = Theme.of(context).colorScheme;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            content: Text(body),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(keep),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: c.error,
                  foregroundColor: c.onError,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action),
              ),
            ],
          ),
        ) ==
        true;
  }

  Future<void> watch(Map<String, dynamic> s) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => LiveScene(api!, s)),
    );
    await refresh();
  }

  Future<void> open(Map<String, dynamic> s) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ViewerPage(api!, s)),
    );
    await refresh();
  }

  Future<void> rename(Map<String, dynamic> s) async {
    final raw = await showPromptDialog(
      context,
      title: 'Szene umbenennen',
      action: 'Speichern',
      label: 'Szenenname',
      initial: s['name'],
      maxLength: 80,
    );
    final name = raw?.trim();
    if (!mounted || name == null || name.isEmpty || name == s['name']) return;
    await attempt(() async {
      await api!.json('PATCH', '/${s['id']}', {'name': name});
      await api!.saveName({...s, 'name': name});
    });
  }

  Future<void> stop(Map<String, dynamic> s) async {
    if (!await confirm(
      'Rekonstruktion von „${s['name']}“ stoppen?',
      'Der aktuelle Fortschritt bleibt nicht erhalten. Du kannst später erneut starten.',
      'Rekonstruktion stoppen',
      keep: 'Rekonstruktion fortsetzen',
    )) {
      return;
    }
    await attempt(() => api!.json('POST', '/${s['id']}/cancel'));
  }

  Future<void> retry(Map<String, dynamic> s) =>
      attempt(() => api!.json('POST', '/${s['id']}/retry'));

  Future<void> remove(Map<String, dynamic> s) async {
    if (!await confirm(
      '„${s['name']}“ löschen?',
      'Aufnahmen und Ergebnisse werden vom Server gelöscht und sind für die Gruppe nicht mehr zugänglich. Die Offline-Kopie auf diesem Gerät wird ebenfalls entfernt.',
      'Szene löschen',
    )) {
      return;
    }
    await attempt(() async {
      await api!.json('DELETE', '/${s['id']}');
      await api!.forget(s['id']);
    });
  }

  Future<void> forget(Map<String, dynamic> s) async {
    if (!await confirm(
      'Offline-Kopie entfernen?',
      '„${s['name']}“ wird von diesem Gerät entfernt. Die Szene auf dem Server bleibt erhalten.',
      'Kopie entfernen',
    )) {
      return;
    }
    await attempt(() => api!.forget(s['id']));
  }

  Widget cover(Map<String, dynamic> s, double width) {
    final c = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: c.surfaceContainerHighest,
      child: Icon(Icons.view_in_ar_outlined, color: c.onSurfaceVariant),
    );
    final px = (width * MediaQuery.devicePixelRatioOf(context)).round();
    if (tab == 0) {
      return Image.network(
        api!.uri('/${s['id']}/assets/cover.jpg').toString(),
        headers: api!.headers,
        fit: BoxFit.cover,
        cacheWidth: px,
        errorBuilder: (_, _, _) => placeholder,
      );
    }
    return FutureBuilder<File?>(
      future: api!.cachedCover(s['id']),
      builder: (_, snap) => snap.data == null
          ? placeholder
          : Image.file(snap.data!, fit: BoxFit.cover, cacheWidth: px),
    );
  }

  List<Widget> librarySlivers() {
    final a = api;
    final c = Theme.of(context).colorScheme;
    if (a == null || !a.connected) {
      return [
        SliverToBoxAdapter(
          child: Notice(
            icon: Icons.cloud_off_outlined,
            title: 'Rekonstruktionsdienst verbinden',
            body: a == null
                ? 'Gib die Serveradresse und den Client-Schlüssel ein, um Szenen anzulegen und die gemeinsame Szenenbibliothek zu öffnen.'
                : 'Zuletzt verbunden mit ${a.host}. Gib den Client-Schlüssel erneut ein. Heruntergeladene Szenen findest du unter „Offline“.',
            action: FilledButton(onPressed: connect, child: const Text('Dienst verbinden')),
          ),
        ),
      ];
    }
    final moving = [
      for (final s in scenes)
        if (pipeline.contains(s['stage']) || s['stage'] == 'draft') s,
    ];
    final stuck = [
      for (final s in scenes)
        if (s['stage'] == 'failed' || s['stage'] == 'canceled') s,
    ];
    final ready = [
      for (final s in scenes)
        if (s['stage'] == 'ready') s,
    ];
    final savedIds = {for (final s in saved) s['id']};
    return [
      if (scenes.isNotEmpty || problem != null)
        SliverToBoxAdapter(
          child: Dashboard(
            host: a.host,
            online: problem == null,
            moving: moving.length,
            ready: ready.length,
            saved: saved.length,
            onConnect: connect,
          ),
        ),
      if (problem != null)
        SliverToBoxAdapter(
          child: Notice(
            icon: Icons.wifi_off_rounded,
            title: 'Keine Verbindung zu ${a.host}',
            body: '$problem Heruntergeladene Szenen bleiben unter „Offline“ verfügbar.',
            tone: c.errorContainer,
            onTone: c.onErrorContainer,
            action: OutlinedButton(onPressed: refresh, child: const Text('Erneut versuchen')),
          ),
        ),
      if (problem != null) const SliverToBoxAdapter(child: SizedBox(height: 8)),
      if (scenes.isEmpty && problem == null)
        const SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyState(
            shape: 'cookie',
            icon: Icons.view_in_ar_outlined,
            title: 'Mit einer Objektumrundung beginnen',
            body: 'Umrunde das ruhende Objekt langsam und nimm ein Video oder mehrere Fotos auf. Fertige Rekonstruktionen erscheinen hier.',
          ),
        ),
      if (moving.isNotEmpty) ...[
        Section('In Bearbeitung', moving.length),
        SliverList.separated(
          itemCount: moving.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final s = moving[i];
            return TaskTile(
              scene: s,
              preview: previews[s['id']],
              onOpen: s['stage'] == 'draft' ? null : () => watch(s),
              actions: [
                ('Umbenennen', () => rename(s)),
                if (s['stage'] == 'draft')
                  ('Szene löschen', () => remove(s))
                else
                  ('Rekonstruktion stoppen', () => stop(s)),
              ],
            );
          },
        ),
      ],
      if (stuck.isNotEmpty) ...[
        Section('Handlung erforderlich', stuck.length),
        SliverList.separated(
          itemCount: stuck.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            final s = stuck[i];
            return TaskTile(
              scene: s,
              onOpen: () => watch(s),
              retry: () => retry(s),
              actions: [('Umbenennen', () => rename(s)), ('Szene löschen', () => remove(s))],
            );
          },
        ),
      ],
      if (ready.isNotEmpty) ...[
        Section('Abgeschlossen', ready.length),
        sceneGrid(
          ready,
          (s) => [
            ('Umbenennen', () => rename(s)),
            if (savedIds.contains(s['id'])) ('Offline-Kopie entfernen', () => forget(s)),
            ('Szene löschen', () => remove(s)),
          ],
          (s) => formatCreated(s['created']),
        ),
      ],
    ];
  }

  List<Widget> offlineSlivers() {
    if (saved.isEmpty) {
      return const [
        SliverFillRemaining(
          hasScrollBody: false,
          child: EmptyState(
            shape: 'clover',
            icon: Icons.download_done_rounded,
            title: 'Noch keine Offline-Szenen',
            body: 'Geöffnete Szenen werden auf diesem Gerät gespeichert und sind auch ohne Netzwerk verfügbar.',
          ),
        ),
      ];
    }
    final total = saved.fold<int>(0, (n, s) => n + (s['bytes'] as int));
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
          child: Text(
            '${saved.length} Szenen, ${formatBytes(total)} belegt',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
      sceneGrid(
        saved,
        (s) => [('Offline-Kopie entfernen', () => forget(s))],
        (s) => formatBytes(s['bytes']),
      ),
    ];
  }

  Widget sceneGrid(
    List<Map<String, dynamic>> items,
    List<(String, VoidCallback)> Function(Map<String, dynamic>) actions,
    String Function(Map<String, dynamic>) detail,
  ) => SliverLayoutBuilder(
    builder: (context, constraints) {
      const gap = 12.0;
      final columns = (constraints.crossAxisExtent / 240).ceil().clamp(2, 5);
      final width =
          (constraints.crossAxisExtent - gap * (columns - 1)) / columns;
      // The caption floats over the cover; keep room for it as text grows.
      final caption = math.max(
        48.0,
        MediaQuery.textScalerOf(context).scale(46),
      );
      return SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: gap,
          crossAxisSpacing: gap,
          mainAxisExtent: math.max(width * 5 / 4, caption + 120),
        ),
        itemCount: items.length,
        itemBuilder: (_, i) {
          final s = items[i];
          return Reveal(
            order: i,
            child: SceneCard(
              name: s['name'],
              detail: detail(s),
              cover: Hero(tag: 'cover-${s['id']}', child: cover(s, width)),
              onOpen: () => open(s),
              actions: actions(s),
            ),
          );
        },
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final connected = api?.connected == true;
    const destinations = [
      (Icons.layers_outlined, Icons.layers_rounded, 'Szenenbibliothek'),
      (Icons.offline_pin_outlined, Icons.offline_pin_rounded, 'Offline'),
    ];
    final content = RefreshIndicator(
      onRefresh: refresh,
      edgeOffset: 72 + MediaQuery.paddingOf(context).top,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverAppBar(
            pinned: true,
            toolbarHeight: 72,
            titleSpacing: 20,
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            scrolledUnderElevation: 0,
            flexibleSpace: const FrostedBar(),
            title: Text(
              destinations[tab].$3,
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            actions: [
              IconButton(
                onPressed: connect,
                tooltip: connected ? 'Verbindungseinstellungen: ${api!.host}' : 'Rekonstruktionsdienst verbinden',
                icon: Icon(
                  connected
                      ? Icons.cloud_done_outlined
                      : Icons.cloud_off_outlined,
                ),
              ),
              const SizedBox(width: 12),
            ],
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              16,
              8,
              16,
              wide ? 32 : 120 + MediaQuery.paddingOf(context).bottom,
            ),
            sliver: SliverMainAxisGroup(
              slivers: tab == 0 ? librarySlivers() : offlineSlivers(),
            ),
          ),
        ],
      ),
    );
    final create = FloatingActionButton.extended(
      onPressed: this.create,
      icon: const Icon(Icons.add_rounded),
      label: const Text('Neue Szene'),
    );
    return Scaffold(
      extendBody: true,
      body: Ambient(
        child: Row(
          children: [
            if (wide)
              SafeArea(
                right: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
                  child: Glass(
                    shared: true,
                    child: NavigationRail(
                      backgroundColor: Colors.transparent,
                      labelType: NavigationRailLabelType.all,
                      groupAlignment: -0.7,
                      destinations: [
                        for (final (icon, selected, label) in destinations)
                          NavigationRailDestination(
                            icon: Icon(icon),
                            selectedIcon: Icon(selected),
                            label: Text(label),
                          ),
                      ],
                      selectedIndex: tab,
                      onDestinationSelected: (v) => setState(() => tab = v),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1040),
                  child: content,
                ),
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: wide && tab == 0 ? create : null,
      bottomNavigationBar: wide
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Row(
                children: [
                  PillSelector<int>(
                    values: const [0, 1],
                    selected: tab,
                    height: 46,
                    itemWidth: 84,
                    label: (v) => destinations[v].$3,
                    icon: (v, on) =>
                        on ? destinations[v].$2 : destinations[v].$1,
                    onChanged: (v) => setState(() => tab = v),
                  ),
                  const Spacer(),
                  AnimatedSwitcher(
                    duration: Durations.medium2,
                    switchInCurve: Easing.emphasizedDecelerate,
                    transitionBuilder: (child, t) => ScaleTransition(
                      scale: t,
                      child: FadeTransition(opacity: t, child: child),
                    ),
                    child: tab == 0 ? create : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
    );
  }
}

/// The bento row at the top of the library: connection, work in flight, results.
class Dashboard extends StatelessWidget {
  const Dashboard({
    super.key,
    required this.host,
    required this.online,
    required this.moving,
    required this.ready,
    required this.saved,
    required this.onConnect,
  });
  final String host;
  final bool online;
  final int moving, ready, saved;
  final VoidCallback onConnect;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    Widget count(String label, int value, IconData icon, Color tone) => Glass(
      shared: true,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: t.textTheme.labelLarge?.copyWith(
                    color: c.onSurfaceVariant,
                  ),
                ),
                Text('$value', style: t.textTheme.headlineMedium),
              ],
            ),
          ),
          Icon(icon, color: tone),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Pressable(
                onTap: onConnect,
                child: Glass(
                  shared: true,
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          _Pulse(color: online ? c.primary : c.error),
                          const SizedBox(width: 8),
                          Text(
                            online ? 'Verbunden' : 'Verbindung unterbrochen',
                            style: t.textTheme.labelLarge?.copyWith(
                              color: online ? c.primary : c.error,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Text(
                        host,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        saved == 0 ? 'Keine Offline-Szenen' : '$saved Szenen offline verfügbar',
                        style: t.textTheme.bodySmall?.copyWith(
                          color: c.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                children: [
                  count(
                    'In Bearbeitung',
                    moving,
                    Icons.motion_photos_on_rounded,
                    c.tertiary,
                  ),
                  const SizedBox(height: 12),
                  count('Abgeschlossen', ready, Icons.view_in_ar_rounded, c.primary),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A status dot with a soft halo. It stays still: animating it would re-run
/// the blur of the glass tile underneath on every frame.
class _Pulse extends StatelessWidget {
  const _Pulse({required this.color});
  final Color color;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      boxShadow: [
        BoxShadow(color: color.withValues(alpha: .45), spreadRadius: 3),
      ],
    ),
    child: const SizedBox.square(dimension: 8),
  );
}

class ConnectSheet extends StatefulWidget {
  const ConnectSheet({super.key, this.origin});
  final String? origin;
  @override
  State<ConnectSheet> createState() => _ConnectSheetState();
}

class _ConnectSheetState extends State<ConnectSheet> {
  late final address = TextEditingController(text: widget.origin ?? '');
  final secret = TextEditingController();
  String? addressError, problem;
  bool testing = false;

  @override
  void dispose() {
    address.dispose();
    secret.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    String origin;
    try {
      origin = StudioApi.normalize(address.text);
    } on FormatException catch (e) {
      return setState(() => addressError = e.message);
    }
    setState(() {
      addressError = problem = null;
      testing = true;
    });
    final value = StudioApi(origin, secret.text);
    try {
      await value.json('GET', '');
      if (mounted) return Navigator.pop(context, value);
    } catch (e) {
      if (mounted) setState(() => problem = explain(e));
    }
    value.client.close();
    if (mounted) setState(() => testing = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Rekonstruktionsdienst verbinden', style: t.textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(
            'Gib die Serveradresse und den Client-Schlüssel ein. Der Schlüssel bleibt nur während dieser App-Sitzung gespeichert.',
            style: TextStyle(color: t.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 24),
          TextField(
            controller: address,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: 'Serveradresse',
              hintText: 'https://studio.example.org',
              errorText: addressError,
              errorMaxLines: 2,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: secret,
            autocorrect: false,
            enableSuggestions: false,
            obscureText: true,
            onSubmitted: (_) => testing ? null : submit(),
            decoration: const InputDecoration(labelText: 'Client-Schlüssel'),
          ),
          if (problem != null) ...[
            const SizedBox(height: 16),
            Semantics(
              liveRegion: true,
              child: Text(
                problem!,
                style: TextStyle(color: t.colorScheme.error),
              ),
            ),
          ],
          const SizedBox(height: 24),
          FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(56),
            ),
            onPressed: testing ? null : submit,
            child: Text(testing ? 'Verbindung wird hergestellt …' : 'Verbinden'),
          ),
        ],
      ),
    );
  }
}

class Notice extends StatelessWidget {
  const Notice({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    required this.action,
    this.tone,
    this.onTone,
  });
  final IconData icon;
  final String title, body;
  final Widget action;
  final Color? tone, onTone;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final fg = onTone ?? t.colorScheme.onSurface;
    final content = Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: onTone ?? t.colorScheme.primary),
          const SizedBox(height: 16),
          Text(title, style: t.textTheme.titleMedium?.copyWith(color: fg)),
          const SizedBox(height: 4),
          Text(body, style: t.textTheme.bodyMedium?.copyWith(color: fg)),
          const SizedBox(height: 16),
          action,
        ],
      ),
    );
    return tone == null
        ? Glass(shared: true, child: content)
        : Card.filled(color: tone, child: content);
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.shape,
    required this.icon,
    required this.title,
    required this.body,
  });
  final String shape;
  final IconData icon;
  final String title, body;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ShapeBadge(
              icon: icon,
              size: 112,
              shape: shape == 'cookie'
                  ? MaterialShapes.cookie9Sided
                  : MaterialShapes.clover4Leaf,
            ),
            const SizedBox(height: 32),
            Text(
              title,
              style: t.textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              body,
              textAlign: TextAlign.center,
              style: t.textTheme.bodyLarge?.copyWith(
                color: t.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 64),
          ],
        ),
      ),
    );
  }
}

class Section extends StatelessWidget {
  const Section(this.title, this.count, {super.key});
  final String title;
  final int count;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 12),
      sliver: SliverToBoxAdapter(
        child: Text.rich(
          TextSpan(
            text: title,
            children: [
              TextSpan(
                text: '  $count',
                style: TextStyle(color: t.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
          style: t.textTheme.titleSmall,
        ),
      ),
    );
  }
}

PopupMenuButton<VoidCallback> actionMenu(
  List<(String, VoidCallback)> actions,
) => PopupMenuButton<VoidCallback>(
  tooltip: 'Weitere Aktionen',
  icon: const Icon(Icons.more_vert_rounded),
  onSelected: (action) => action(),
  itemBuilder: (_) => [
    for (final (label, action) in actions)
      PopupMenuItem(value: action, child: Text(label)),
  ],
);

class SceneCard extends StatelessWidget {
  const SceneCard({
    super.key,
    required this.name,
    required this.detail,
    required this.cover,
    required this.onOpen,
    required this.actions,
  });
  final String name, detail;
  final Widget cover;
  final VoidCallback onOpen;
  final List<(String, VoidCallback)> actions;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final dark = t.brightness == Brightness.dark;
    const shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.all(Radius.circular(28)),
    );
    return Semantics(
      label: '$name, $detail',
      child: Pressable(
        onTap: onOpen,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            shape: shape,
            shadows: [
              BoxShadow(
                color: t.colorScheme.shadow.withValues(alpha: dark ? .4 : .14),
                blurRadius: 24,
                spreadRadius: -6,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          position: DecorationPosition.background,
          child: ClipRSuperellipse(
            borderRadius: const BorderRadius.all(Radius.circular(28)),
            child: Stack(
              fit: StackFit.expand,
              children: [
                cover,
                // A hairline keeps light covers from dissolving into the page.
                DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: shape.copyWith(
                      side: BorderSide(
                        color: (dark ? Colors.white : Colors.black).withValues(
                          alpha: .1,
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 8,
                  right: 8,
                  bottom: 8,
                  child: Glass(
                    radius: 20,
                    opaque: true,
                    padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 0, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: ExcludeSemantics(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.textTheme.titleSmall,
                                ),
                                Text(
                                  detail,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.textTheme.bodySmall?.copyWith(
                                    color: t.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        actionMenu(actions),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class TaskTile extends StatelessWidget {
  const TaskTile({
    super.key,
    required this.scene,
    required this.actions,
    this.preview,
    this.onOpen,
    this.retry,
  });
  final Map<String, dynamic> scene;
  final List<(String, VoidCallback)> actions;
  final Preview? preview;
  final VoidCallback? onOpen, retry;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    final stage = scene['stage'] as String;
    final failed = stage == 'failed';
    final moving = trackIndex(stage) >= 0 && stage != 'ready';
    final facts = stageFacts(stage, preview);
    final error = scene['error'] as String?;
    final p = preview;
    final leading = p != null && p.count > 0
        ? PreviewThumb(preview: p)
        : ShapeBadge(
            size: 56,
            shape: failed
                ? MaterialShapes.softBurst
                : MaterialShapes.cookie9Sided,
            background: failed ? c.errorContainer : c.secondaryContainer,
            foreground: failed ? c.onErrorContainer : c.onSecondaryContainer,
            icon: switch (stage) {
              'failed' => Icons.error_outline_rounded,
              'canceled' => Icons.stop_circle_outlined,
              'draft' => Icons.cloud_upload_outlined,
              'queued' => Icons.schedule_rounded,
              _ => Icons.auto_awesome_outlined,
            },
          );
    final progress = stage == 'training' && p?.splats == true
        ? ((p!.info['step'] as num? ?? 0) / (p.info['steps'] as num? ?? 1))
              .toDouble()
        : null;
    return Pressable(
      onTap: onOpen,
      child: Glass(
        shared: true,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 14, 0, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              leading,
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      scene['name'],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      stageNames[stage] ?? stage,
                      style: t.textTheme.bodySmall?.copyWith(
                        color: c.onSurfaceVariant,
                      ),
                    ),
                    if (facts != null && moving)
                      Text(
                        facts,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.textTheme.bodySmall?.copyWith(
                          color: c.primary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    if (error != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        error,
                        style: t.textTheme.bodySmall?.copyWith(
                          color: failed ? c.error : c.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (moving) ...[
                      const SizedBox(height: 10),
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 8),
                        child: StageTrack(stage: stage, progress: progress),
                      ),
                    ],
                    if (retry != null) ...[
                      const SizedBox(height: 12),
                      FilledButton.tonal(
                        onPressed: retry,
                        child: const Text('Erneut versuchen'),
                      ),
                    ],
                  ],
                ),
              ),
              actionMenu(actions),
            ],
          ),
        ),
      ),
    );
  }
}
