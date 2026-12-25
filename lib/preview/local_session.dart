import 'package:flutter/material.dart';
import 'package:fungi_app/ui/widgets/workspace_session.dart';
import 'sample_network.dart';

enum StatusLayout {
  minimal('Minimal'),
  compact('Compact'),
  tree('Device tree');

  const StatusLayout(this.label);
  final String label;
  String get letter => ['A', 'B', 'C'][index];
}

enum LocalState {
  online('Online'),
  external('External'),
  offline('Offline');

  const LocalState(this.label);
  final String label;
}

/// One mock, shared between the lab controls, the directory and open panels.
class PreviewSession extends ChangeNotifier with WorkspaceSession {
  LocalState state = LocalState.online;
  @override
  String platform = 'macOS';
  @override
  bool starting = false;
  bool _disposed = false;
  @override
  bool get offline => state == LocalState.offline;

  void set(LocalState next) {
    starting = false;
    state = next;
    notifyListeners();
  }

  void setPlatform(String name) {
    platform = name;
    notifyListeners();
  }

  @override
  Future<void> retry() async {
    if (!offline || starting) return;
    starting = true;
    notifyListeners();
    await Future<void>.delayed(const Duration(milliseconds: 720));
    if (!_disposed && starting) set(LocalState.online);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  @override
  Widget watch(WidgetBuilder body) => ListenableBuilder(
    listenable: this,
    builder: (context, _) => body(context),
  );
  @override
  String get host => local.host;
  @override
  String get peer => local.peer;
  @override
  String get version => '0.8.1';
  @override
  bool get external => state == LocalState.external;
  @override
  String get note => 'Simulated device · Preview only';
  void advanced(BuildContext context) => show(
    context,
    extras: const [
      Divider(),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text('Runtime capability'),
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Local services'),
            subtitle: Text('TCP forwarding and web access'),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Allowed paths'),
            subtitle: Text('~/Fungi/Services'),
          ),
        ],
      ),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text('Network diagnostics'),
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Discovery'),
            subtitle: Text('mDNS · Local network'),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Private IP'),
            subtitle: Text('192.0.2.10'),
          ),
        ],
      ),
    ],
  );
}
