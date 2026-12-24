import 'package:fungi_app/ui/widgets/service_directory_model.dart';

enum Scenario {
  network('Demo network'),
  offline('Offline device'),
  empty('Empty network');

  const Scenario(this.label);
  final String label;
}

class SampleService {
  SampleService(
    this.device,
    this.name,
    this.kind,
    this.port, {
    this.running = true,
  });
  DirectoryDevice device;
  final String name, kind;
  final int? port;
  bool running;
  int? localPort;
  bool favorite = false;
}

const local = DirectoryDevice(
  'This device',
  'fungi-workstation',
  'demo-local',
  isLocal: true,
);
const home = DirectoryDevice('Home server', 'home-server', 'demo-home');
const studio = DirectoryDevice('Studio Mac', 'studio-mac', 'demo-studio');
const archive = DirectoryDevice(
  'Archive NAS',
  'archive-nas',
  'demo-archive',
  online: false,
);

const edge = DirectoryDevice('Edge node', 'edge-node', 'demo-edge');

List<SampleService> sampleServices() => [
  SampleService(local, 'Local Preview', 'Web', 5173),
  SampleService(local, 'Ollama', 'TCP', 11434),
  SampleService(local, 'Sandbox API', 'Web', 8000, running: false)
    ..favorite = true,
  SampleService(local, 'Workstation SSH', 'TCP', 22),
  SampleService(home, 'Grafana', 'Web', 3000)..favorite = true,
  SampleService(home, 'Jellyfin', 'Web', 8096),
  SampleService(home, 'MinIO', 'Web', 9001),
  SampleService(home, 'PostgreSQL', 'TCP', 5432)..favorite = true,
  SampleService(home, 'Redis', 'TCP', 6379, running: false),
  SampleService(home, 'SSH', 'TCP', 22),
  SampleService(home, 'Vaultwarden', 'Web', 8080),
  SampleService(home, 'Whoami', 'Web', 8081, running: false),
  SampleService(studio, 'Grafana', 'Web', 3000),
  SampleService(studio, 'Design Preview', 'Web', 4173),
  SampleService(studio, 'File Share', 'TCP', 445),
  SampleService(studio, 'SSH', 'TCP', 22),
  SampleService(studio, 'Storybook', 'Web', 6006, running: false),
  SampleService(edge, 'API Gateway', 'Web', 8080),
  SampleService(edge, 'MQTT Broker', 'TCP', 1883),
  SampleService(edge, 'Prometheus', 'Web', 9090),
  SampleService(edge, 'SSH', 'TCP', 22),
  SampleService(archive, 'Archive Share', 'TCP', 445),
  SampleService(archive, 'Backup Console', 'Web', 8200),
  SampleService(archive, 'Restic Repository', 'TCP', 8000),
];

const nearbyDevice = DirectoryDevice(
  'Office mini',
  'office-mini',
  'demo-office',
);
