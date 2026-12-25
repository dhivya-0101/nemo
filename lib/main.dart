import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:syncfusion_flutter_gauges/gauges.dart';
import 'package:flutter_joystick/flutter_joystick.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_bluetooth_serial/flutter_bluetooth_serial.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  debugPrint = (String? message, {int? wrapWidth}) {
    if (message != null) {
      print("[${DateTime.now().toIso8601String().substring(11, 23)}] $message");
    }
  };
  runApp(const NemoControllerApp());
}

class NemoControllerApp extends StatelessWidget {
  const NemoControllerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: "Nemo Controller",
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF1E2329),
        primaryColor: Colors.cyan,
      ),
      home: const DroneControllerPage(),
      debugShowCheckedModeBanner: false,
    );
  }
}

class DroneControllerPage extends StatefulWidget {
  const DroneControllerPage({super.key});

  @override
  State<DroneControllerPage> createState() => _DroneControllerPageState();
}

class _DroneControllerPageState extends State<DroneControllerPage> {
  bool isWifiConnected = false;
  bool isBluetoothConnected = false;
  bool isRemote = false;
  bool isFlying = false;
  double batteryLevel = 0;
  double droneSpeed = 0;

  // WebRTC for video
  RTCPeerConnection? _pc;
  RTCDataChannel? _dataChannel;
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  bool _isRendererInitialized = false;
  bool _isWebRTCInitializing = false;

  // HC-05 Bluetooth Serial
  BluetoothConnection? _bluetoothConnection;
  List<BluetoothDevice> _pairedDevices = [];
  bool _isConnecting = false;
  String _hc05Name = "HC-05";
  bool _permissionsGranted = false;
  bool _bluetoothEnabled = false;
  String _permissionStatus = "Checking...";

  String localUrl = "http://192.168.0.101:8080";
  String tailscaleUrl = "http://100.77.124.52:8080";
  String tailscaleHostname = "nemo-pi.tailnet-name.ts.net";
  Timer? _reconnectTimer;

  final String turnUrl = "turn:YOUR_TURN_SERVER_IP:3478";
  final String turnUsername = "TURN_USERNAME";
  final String turnCredential = "TURN_PASSWORD";

  String _btBuffer = "";

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    await _initializeRenderer();
    await _resolvePiIp();
    await _requestAllPermissions();
    await Future.delayed(const Duration(milliseconds: 1000)); // Longer delay for permissions
    _checkAllConnections();
    _reconnectTimer = Timer.periodic(const Duration(seconds: 15), (timer) {
      if (mounted && (!isWifiConnected || !isBluetoothConnected)) {
        _checkAllConnections();
      }
    });
  }

  Future<void> _requestAllPermissions() async {
    debugPrint("🔐 Requesting Bluetooth permissions...");
    
    try {
      if (Platform.isAndroid) {
        // Check Android version
        int androidVersion = 0;
        try {
          final String version = Platform.version;
          debugPrint("Platform version: $version");
        } catch (e) {
          debugPrint("Could not determine Android version: $e");
        }

        // Request all necessary permissions
        Map<Permission, PermissionStatus> statuses = await [
          Permission.bluetoothScan,
          Permission.bluetoothConnect,
          Permission.location,
          Permission.locationWhenInUse,
        ].request();

        debugPrint("📋 Permission statuses:");
        statuses.forEach((permission, status) {
          debugPrint("  ${permission.toString()}: ${status.toString()}");
        });

        // Check if critical permissions are granted
        bool bluetoothScanGranted = statuses[Permission.bluetoothScan]?.isGranted ?? false;
        bool bluetoothConnectGranted = statuses[Permission.bluetoothConnect]?.isGranted ?? false;
        bool locationGranted = statuses[Permission.location]?.isGranted ?? 
                               statuses[Permission.locationWhenInUse]?.isGranted ?? false;

        bool allGranted = bluetoothScanGranted && bluetoothConnectGranted && locationGranted;
        
        if (mounted) {
          setState(() {
            _permissionsGranted = allGranted;
            if (!bluetoothScanGranted) {
              _permissionStatus = "Need: Bluetooth Scan";
            } else if (!bluetoothConnectGranted) {
              _permissionStatus = "Need: Bluetooth Connect";
            } else if (!locationGranted) {
              _permissionStatus = "Need: Location";
            } else {
              _permissionStatus = "Permissions OK";
            }
          });
        }

        if (allGranted) {
          debugPrint("✅ All Bluetooth permissions granted!");
          await _checkBluetoothEnabled();
        } else {
          debugPrint("❌ Some permissions denied");
          // Show dialog after a short delay to ensure UI is ready
          Future.delayed(const Duration(milliseconds: 500), () {
            if (mounted) _showPermissionDialog();
          });
        }
      }
    } catch (e) {
      debugPrint("❌ Permission request error: $e");
      if (mounted) {
        setState(() {
          _permissionsGranted = false;
          _permissionStatus = "Permission Error";
        });
      }
    }
  }

  void _showPermissionDialog() {
    if (!mounted) return;
    
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF2A2F37),
        title: const Row(
          children: [
            Icon(Icons.warning, color: Colors.orange),
            SizedBox(width: 8),
            Text("Permissions Required"),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              "To connect to HC-05 Bluetooth, you must grant:",
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            _permissionItem("Bluetooth Scan", "Find nearby Bluetooth devices"),
            _permissionItem("Bluetooth Connect", "Connect to HC-05"),
            _permissionItem("Location", "Required for Bluetooth on Android"),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.orange.withOpacity(0.2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Row(
                children: [
                  Icon(Icons.info_outline, size: 16, color: Colors.orange),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      "Allow ALL permissions when prompted!",
                      style: TextStyle(fontSize: 12, color: Colors.orange),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
            },
            child: const Text("Later"),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.cyan,
              foregroundColor: Colors.black,
            ),
            icon: const Icon(Icons.settings),
            onPressed: () {
              Navigator.pop(context);
              openAppSettings();
            },
            label: const Text("Grant Permissions"),
          ),
        ],
      ),
    );
  }

  Widget _permissionItem(String title, String description) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.check_circle_outline, size: 16, color: Colors.cyan),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                Text(description, style: const TextStyle(fontSize: 11, color: Colors.white70)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _checkBluetoothEnabled() async {
    try {
      bool? isEnabled = await FlutterBluetoothSerial.instance.isEnabled;
      debugPrint("Bluetooth enabled: $isEnabled");
      
      if (mounted) {
        setState(() => _bluetoothEnabled = isEnabled ?? false);
      }
      
      if (isEnabled == false) {
        debugPrint("⚠️ Bluetooth is disabled, requesting enable...");
        bool? enabled = await FlutterBluetoothSerial.instance.requestEnable();
        debugPrint("Bluetooth enabled after request: $enabled");
        
        if (mounted) {
          setState(() => _bluetoothEnabled = enabled ?? false);
        }

        if (enabled == false) {
          _showBluetoothDisabledDialog();
        }
      }
    } catch (e) {
      debugPrint("❌ Bluetooth check error: $e");
      if (mounted) {
        setState(() => _bluetoothEnabled = false);
      }
    }
  }

  void _showBluetoothDisabledDialog() {
    if (!mounted) return;
    
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Bluetooth Disabled"),
        content: const Text(
          "Please enable Bluetooth to connect to HC-05.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(context);
              await FlutterBluetoothSerial.instance.requestEnable();
              await _checkBluetoothEnabled();
            },
            child: const Text("Enable Bluetooth"),
          ),
        ],
      ),
    );
  }

  Future<void> _initializeRenderer() async {
    try {
      await _remoteRenderer.initialize();
      if (mounted) setState(() => _isRendererInitialized = true);
    } catch (e) {
      debugPrint("Renderer init failed: $e");
    }
  }

  Future<void> _closeAllConnections() async {
    await _disconnectBluetooth();
    await _closePeerConnection();
    if (mounted) {
      setState(() {
        isWifiConnected = false;
        isBluetoothConnected = false;
      });
    }
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _remoteRenderer.dispose();
    _closeAllConnections();
    super.dispose();
  }

  Future<void> _checkAllConnections() async {
    if (!mounted) return;
    if (!isWifiConnected) await _attemptWifiConnection();
    if (!isBluetoothConnected && _permissionsGranted && _bluetoothEnabled) {
      await _attemptBluetoothConnection();
    }
  }

  // ==================== BLUETOOTH HC-05 METHODS ====================

  Future<void> _attemptBluetoothConnection() async {
    if (_isConnecting || isBluetoothConnected) return;
    
    if (!_permissionsGranted) {
      debugPrint("❌ Cannot connect: Permissions not granted");
      return;
    }

    if (!_bluetoothEnabled) {
      debugPrint("❌ Cannot connect: Bluetooth not enabled");
      await _checkBluetoothEnabled();
      return;
    }

    setState(() => _isConnecting = true);

    try {
      debugPrint("🔍 Getting bonded devices...");
      _pairedDevices = await FlutterBluetoothSerial.instance.getBondedDevices();
      debugPrint("Found ${_pairedDevices.length} paired device(s)");
      
      // Find HC-05 device
      BluetoothDevice? hc05Device;
      for (var device in _pairedDevices) {
        debugPrint("  📱 Device: ${device.name ?? 'Unknown'} (${device.address})");
        if (device.name != null && 
            (device.name!.toUpperCase().contains("HC-05") || 
             device.name!.toUpperCase().contains("HC-06") ||
             device.name!.toUpperCase().contains("HC05") ||
             device.name!.toUpperCase().contains("HC06"))) {
          hc05Device = device;
          debugPrint("    ✅ Found HC-05 compatible device!");
          break;
        }
      }

      if (hc05Device == null) {
        debugPrint("❌ HC-05 not found in ${_pairedDevices.length} paired devices");
        if (mounted) {
          setState(() => _isConnecting = false);
          _showNoPairedDeviceDialog();
        }
        return;
      }

      debugPrint("🔗 Attempting connection to: ${hc05Device.name} (${hc05Device.address})");

      // Connect to HC-05
      _bluetoothConnection = await BluetoothConnection.toAddress(hc05Device.address);
      
      if (mounted) {
        setState(() {
          isBluetoothConnected = true;
          _isConnecting = false;
          _hc05Name = hc05Device?.name ?? "HC-05";
        });
      }

      debugPrint("✅ HC-05 Connected successfully!");

      // Listen for incoming data
      _bluetoothConnection!.input!.listen(
        (data) {
          _handleBluetoothData(data);
        },
        onDone: () {
          debugPrint("❌ HC-05 disconnected");
          if (mounted) {
            setState(() => isBluetoothConnected = false);
          }
          _checkAllConnections();
        },
        onError: (error) {
          debugPrint("❌ HC-05 error: $error");
          if (mounted) {
            setState(() => isBluetoothConnected = false);
          }
        },
      );
    } catch (e) {
      debugPrint("❌ Failed to connect to HC-05: $e");
      if (mounted) {
        setState(() {
          isBluetoothConnected = false;
          _isConnecting = false;
        });
      }
    }
  }

  void _showNoPairedDeviceDialog() {
    if (!mounted) return;
    
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.bluetooth_disabled, color: Colors.orange),
            SizedBox(width: 8),
            Text("HC-05 Not Found"),
          ],
        ),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Your HC-05 is not paired with this device.",
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            SizedBox(height: 12),
            Text("To pair HC-05:"),
            SizedBox(height: 8),
            Text("1. Open Android Bluetooth settings"),
            Text("2. Search for new devices"),
            Text("3. Pair with 'HC-05' or 'HC-06'"),
            Text("4. PIN: 1234 or 0000"),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Cancel"),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.bluetooth_searching),
            onPressed: () {
              Navigator.pop(context);
              FlutterBluetoothSerial.instance.openSettings();
            },
            label: const Text("Open Bluetooth Settings"),
          ),
        ],
      ),
    );
  }

  Future<void> _disconnectBluetooth() async {
    try {
      if (_bluetoothConnection != null && _bluetoothConnection!.isConnected) {
        await _bluetoothConnection!.close();
        debugPrint("Bluetooth disconnected");
      }
      _bluetoothConnection = null;
      _btBuffer = "";
      if (mounted) setState(() => isBluetoothConnected = false);
    } catch (e) {
      debugPrint("Error disconnecting Bluetooth: $e");
    }
  }

  void _handleBluetoothData(List<int> data) {
    if (data.isEmpty) return;
    try {
      String incoming = utf8.decode(data);
      _btBuffer += incoming;
      
      while (_btBuffer.contains('\n')) {
        int newlineIndex = _btBuffer.indexOf('\n');
        String message = _btBuffer.substring(0, newlineIndex).trim();
        _btBuffer = _btBuffer.substring(newlineIndex + 1);
        
        if (message.isNotEmpty) {
          debugPrint("📥 Received: $message");
          _processBluetoothMessage(message);
        }
      }
      
      if (_btBuffer.length > 500) {
        debugPrint("⚠️ Buffer overflow, clearing");
        _btBuffer = "";
      }
    } catch (e) {
      debugPrint("Error processing Bluetooth data: $e");
      _btBuffer = "";
    }
  }

  void _processBluetoothMessage(String message) {
    try {
      final data = jsonDecode(message);
      
      if (data["type"] == "telemetry" && mounted) {
        setState(() {
          batteryLevel = (data["battery"] ?? batteryLevel).toDouble();
          droneSpeed = (data["speed"] ?? droneSpeed).toDouble();
        });
      } else if (data["type"] == "status") {
        debugPrint("Status: ${data["message"]}");
      } else if (data["type"] == "error") {
        debugPrint("⚠️ Error from Arduino: ${data["message"]}");
      }
    } catch (e) {
      debugPrint("Error parsing JSON: $e");
    }
  }

  void _sendBluetoothCommand(Map<String, dynamic> cmd) {
    if (!isBluetoothConnected || _bluetoothConnection == null) {
      debugPrint("❌ Cannot send: Bluetooth not connected");
      return;
    }

    try {
      final jsonString = jsonEncode(cmd);
      final bytes = utf8.encode(jsonString + '\n');
      _bluetoothConnection!.output.add(bytes);
      debugPrint("📤 Sent: $jsonString");
    } catch (e) {
      debugPrint("❌ Error sending command: $e");
    }
  }

  void _showBluetoothDevicesDialog() async {
    if (!_permissionsGranted) {
      _showPermissionDialog();
      return;
    }

    if (!_bluetoothEnabled) {
      await _checkBluetoothEnabled();
      return;
    }

    try {
      debugPrint("🔄 Refreshing paired devices list...");
      _pairedDevices = await FlutterBluetoothSerial.instance.getBondedDevices();
      debugPrint("Found ${_pairedDevices.length} paired device(s)");
    } catch (e) {
      debugPrint("❌ Error getting paired devices: $e");
    }

    if (!mounted) return;

    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text("Select Bluetooth Device"),
          content: SizedBox(
            width: double.maxFinite,
            child: _pairedDevices.isEmpty
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.bluetooth_disabled, size: 48, color: Colors.orange),
                      const SizedBox(height: 16),
                      Text(
                        _permissionsGranted 
                          ? "No paired devices found.\n\nPair your HC-05 in Android Bluetooth settings first.\n\nPIN: 1234 or 0000"
                          : "Permissions not granted.\n\nPlease allow Bluetooth and Location permissions.",
                        textAlign: TextAlign.center,
                      ),
                      if (_permissionsGranted) ...[
                        const SizedBox(height: 16),
                        const Text(
                          "Looking for:",
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                        ),
                        const Text(
                          "HC-05, HC-06, or similar",
                          style: TextStyle(fontSize: 11, color: Colors.cyan),
                        ),
                      ],
                    ],
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: _pairedDevices.length,
                    itemBuilder: (context, index) {
                      final device = _pairedDevices[index];
                      final isConnected = isBluetoothConnected && device.name == _hc05Name;
                      final isHC05 = device.name != null && 
                          (device.name!.toUpperCase().contains("HC-05") || 
                           device.name!.toUpperCase().contains("HC-06"));
                      
                      return ListTile(
                        title: Text(
                          device.name ?? "Unknown Device",
                          style: TextStyle(
                            fontWeight: isConnected ? FontWeight.bold : FontWeight.normal,
                            color: isHC05 ? Colors.cyan : Colors.white70,
                          ),
                        ),
                        subtitle: Text(
                          device.address + (isHC05 ? " • Recommended" : ""),
                          style: TextStyle(
                            fontSize: 11,
                            color: isHC05 ? Colors.cyan : Colors.white60,
                          ),
                        ),
                        leading: Icon(
                          isHC05 ? Icons.bluetooth_connected : Icons.bluetooth,
                          color: isConnected ? Colors.green : (isHC05 ? Colors.cyan : Colors.white70),
                        ),
                        trailing: isConnected
                            ? const Icon(Icons.check_circle, color: Colors.green)
                            : null,
                        onTap: () {
                          _hc05Name = device.name ?? "HC-05";
                          Navigator.pop(context);
                          _disconnectBluetooth();
                          Future.delayed(const Duration(milliseconds: 500), () {
                            _attemptBluetoothConnection();
                          });
                        },
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("Cancel"),
            ),
            if (!_permissionsGranted)
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.cyan,
                  foregroundColor: Colors.black,
                ),
                icon: const Icon(Icons.settings),
                onPressed: () {
                  Navigator.pop(context);
                  openAppSettings();
                },
                label: const Text("Grant Permissions"),
              )
            else if (_pairedDevices.isEmpty)
              ElevatedButton.icon(
                icon: const Icon(Icons.bluetooth_searching),
                onPressed: () {
                  Navigator.pop(context);
                  FlutterBluetoothSerial.instance.openSettings();
                },
                label: const Text("Pair Device"),
              )
            else
              ElevatedButton.icon(
                icon: const Icon(Icons.refresh),
                onPressed: () async {
                  _pairedDevices = await FlutterBluetoothSerial.instance.getBondedDevices();
                  if (context.mounted) {
                    Navigator.pop(context);
                    _showBluetoothDevicesDialog();
                  }
                },
                label: const Text("Refresh"),
              ),
          ],
        );
      },
    );
  }

  // ==================== WIFI/WebRTC METHODS ====================

  Future<void> _attemptWifiConnection() async {
    String? baseUrl;
    bool remoteStatus = false;
    
    // Check connectivity type
    final List<ConnectivityResult> connectivityResult = await (Connectivity().checkConnectivity());
    final bool isMobile = connectivityResult.contains(ConnectivityResult.mobile);
    final bool isWifi = connectivityResult.contains(ConnectivityResult.wifi) || 
                        connectivityResult.contains(ConnectivityResult.ethernet);

    debugPrint("Network status: $connectivityResult (Mobile: $isMobile, Wifi: $isWifi)");

    if (isMobile) {
      // If mobile data, prioritized remote connection
      try {
        final response = await http.get(Uri.parse("$tailscaleUrl/ping"))
            .timeout(const Duration(seconds: 3));
        if (response.statusCode == 200) {
          baseUrl = tailscaleUrl;
          remoteStatus = true;
          debugPrint("✅ Connected via Mobile Data (Remote)");
        }
      } catch (e) {
        debugPrint("Mobile connection failed: $e");
      }
    } else {
      // If WiFi/Ethernet, try Local IP first
      try {
        final response = await http.get(Uri.parse("$localUrl/ping"))
            .timeout(const Duration(seconds: 2));
        if (response.statusCode == 200) {
          baseUrl = localUrl;
          remoteStatus = false;
          debugPrint("✅ Connected via Local Network");
        }
      } catch (e) {
        debugPrint("Local ping failed: $e");
      }

      // If Local failed, try Tailscale/Remote
      if (baseUrl == null) {
         try {
          final response = await http.get(Uri.parse("$tailscaleUrl/ping"))
              .timeout(const Duration(seconds: 3));
          if (response.statusCode == 200) {
            baseUrl = tailscaleUrl;
            remoteStatus = true;
            debugPrint("✅ Connected via Web (Remote) on WiFi");
          }
        } catch (e) {
          debugPrint("Tailscale ping failed: $e");
        }
      }
    }

    if (mounted) {
      bool newWifiConnected = baseUrl != null;
      setState(() {
        isWifiConnected = newWifiConnected;
        isRemote = remoteStatus;
      });
      if (newWifiConnected) {
        // Prevent re-initialization if already connected/connecting or currently initializing
        bool isWebRTCHealthy = _pc != null && 
          (_pc!.connectionState == RTCPeerConnectionState.RTCPeerConnectionStateConnected ||
           _pc!.connectionState == RTCPeerConnectionState.RTCPeerConnectionStateConnecting ||
           _pc!.iceConnectionState == RTCIceConnectionState.RTCIceConnectionStateConnected ||
           _pc!.iceConnectionState == RTCIceConnectionState.RTCIceConnectionStateChecking);

        if (!isWebRTCHealthy && !_isWebRTCInitializing) {
           await _initWebRTC(baseUrl!);
        } else {
           debugPrint("✅ WebRTC already connected or initializing, skipping init.");
        }
      }
    }
  }

  String _setMediaCodec(String sdp, String codec) {
    String newSdp = sdp;
    final lines = sdp.split('\r\n');
    final videoLines = lines.where((line) => line.startsWith('m=video')).toList();
    if (videoLines.isEmpty) return sdp;
    final videoLine = videoLines.first;
    final rtpmapLines = lines.where((line) => line.startsWith('a=rtpmap')).toList();
    String? pt;
    for (final line in rtpmapLines) {
      if (line.contains(codec)) {
        pt = line.split(' ')[0].split(':').last;
        break;
      }
    }
    if (pt != null) {
      final parts = videoLine.split(' ');
      final otherPts = parts.sublist(3).where((p) => p != pt).join(' ');
      final newVideoLine = "${parts.sublist(0, 3).join(' ')} $pt $otherPts";
      newSdp = newSdp.replaceAll(videoLine, newVideoLine);
    }
    return newSdp;
  }

  Future<void> _initWebRTC(String baseUrl) async {
    if (_isWebRTCInitializing) {
      debugPrint("⚠️ already initializing WebRTC, ignoring request");
      return;
    }
    
    _isWebRTCInitializing = true;

    try {
      final iceServers = [
        {"urls": "stun:stun.l.google.com:19302"},
        if (turnUrl != "turn:YOUR_TURN_SERVER_IP:3478")
          {"urls": turnUrl, "username": turnUsername, "credential": turnCredential},
      ];
      final config = {
        "iceServers": iceServers,
        "iceTransportPolicy": "all",
        "bundlePolicy": "max-bundle",
      };
      await _closePeerConnection();
      _pc = await createPeerConnection(config);

      _pc?.onIceConnectionState = (state) {
        debugPrint("❄️ ICE Connection State: $state");
        if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
          debugPrint("❌ ICE Failed: Triggering reconnect...");
          if (mounted) setState(() => isWifiConnected = false);
          _checkAllConnections();
        } else if (state == RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
          debugPrint("⚠️ ICE Disconnected: Waiting for recovery...");
          // Do not immediately disconnect, allow potential recovery
        }
      };

      _pc?.onIceCandidate = (RTCIceCandidate? candidate) async {
        if (candidate != null) {
          try {
            await http.post(
              Uri.parse("$baseUrl/candidate"),
              headers: {"Content-Type": "application/json"},
              body: jsonEncode({
                "candidate": candidate.candidate,
                "sdpMid": candidate.sdpMid,
                "sdpMLineIndex": candidate.sdpMLineIndex,
              }),
            ).timeout(const Duration(seconds: 3));
          } catch (e) {
            // Ignore
          }
        }
      };

      _pc?.onTrack = (event) {
        if (event.track.kind == "video" && mounted) {
          setState(() {
            _remoteRenderer.srcObject = event.streams.isNotEmpty ? event.streams[0] : null;
          });
        }
      };

      await _pc?.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );

      final offer = await _pc?.createOffer({});
      if (offer == null) return;
      final optimizedSdp = _setMediaCodec(offer.sdp!, 'H264');
      final optimizedOffer = RTCSessionDescription(optimizedSdp, offer.type);
      await _pc?.setLocalDescription(optimizedOffer);

      final response = await http
          .post(
            Uri.parse("$baseUrl/offer"),
            headers: {"Content-Type": "application/json"},
            body: jsonEncode({"sdp": optimizedOffer.sdp, "type": optimizedOffer.type}),
          )
          .timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final answer = RTCSessionDescription(data["sdp"], data["type"]);
        await _pc?.setRemoteDescription(answer);
      }
    } catch (e) {
      debugPrint("❌ WebRTC Init Error: $e");
      if (mounted) setState(() => isWifiConnected = false);
    } finally {
      _isWebRTCInitializing = false;
    }
  }

  Future<void> _closePeerConnection() async {
    try {
      if (_dataChannel != null) {
        try { await _dataChannel?.close(); } catch (_) {}
        _dataChannel = null;
      }
      if (_pc != null) {
        try { await _pc?.close(); } catch (_) {}
        _pc = null;
      }
      if (mounted) setState(() => _remoteRenderer.srcObject = null);
    } catch (e) {
      debugPrint("Error closing peer connection: $e");
    }
  }

  Future<void> _resolvePiIp() async {
    try {
      final result = await InternetAddress.lookup(tailscaleHostname)
          .timeout(const Duration(seconds: 3));
      if (result.isNotEmpty) {
        tailscaleUrl = "http://${result.first.address}:8080";
      }
    } catch (e) {
      debugPrint("DNS resolution failed: $e");
    }
  }

  void _showIpDialog() {
    final controller = TextEditingController(text: localUrl);
    showDialog(
      context: context,
      builder: (context) {
        return LayoutBuilder(
          builder: (context, constraints) {
            return Dialog(
              backgroundColor: const Color(0xFF2A2F37),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              insetPadding: EdgeInsets.symmetric(
                horizontal: 40,
                vertical: MediaQuery.of(context).viewInsets.bottom > 0 ? 10 : 24,
              ),
              child: Container(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight * 0.9,
                ),
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          "Set Raspberry Pi IP",
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: controller,
                          autofocus: true,
                          style: const TextStyle(color: Colors.white, fontSize: 15),
                          decoration: const InputDecoration(
                            hintText: "e.g. http://192.168.0.101:8080",
                            hintStyle: TextStyle(color: Colors.white54, fontSize: 13),
                            border: InputBorder.none,
                            enabledBorder: UnderlineInputBorder(
                              borderSide: BorderSide(color: Colors.white54),
                            ),
                            focusedBorder: UnderlineInputBorder(
                              borderSide: BorderSide(color: Colors.cyan, width: 2),
                            ),
                            contentPadding: EdgeInsets.symmetric(vertical: 8),
                          ),
                        ),
                        const SizedBox(height: 20),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text("Cancel", style: TextStyle(color: Colors.white70)),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.cyan,
                                foregroundColor: Colors.black,
                                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
                              ),
                              onPressed: () {
                                setState(() => localUrl = controller.text.trim());
                                Navigator.pop(context);
                                _attemptWifiConnection();
                              },
                              child: const Text("Save"),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  // ==================== UI BUILD METHODS ====================

 // Replace the entire build() method and helper widgets with this:

@override
Widget build(BuildContext context) {
  // ✅ Controls now depend ONLY on Bluetooth
  final bool controlsEnabled = isBluetoothConnected;

  final Color wifiColor = isWifiConnected ? (isRemote ? Colors.blue : Colors.green) : Colors.red;
  final String wifiStatus = isWifiConnected ? (isRemote ? "REMOTE" : "LOCAL") : "OFF";
  final Color btColor = isBluetoothConnected ? Colors.cyan : (_isConnecting ? Colors.yellow : Colors.red);
  final String btStatus = isBluetoothConnected ? "CONNECTED" : (_isConnecting ? "CONNECTING..." : "DISCONNECTED");

  return Scaffold(
    body: Stack(
      children: [
        // FULLSCREEN VIDEO BACKGROUND
        Positioned.fill(
          child: Container(
            color: Colors.black,
            child: isWifiConnected
                ? (!_isRendererInitialized
                    ? const Center(child: CircularProgressIndicator())
                    : RTCVideoView(
                        _remoteRenderer,
                        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                      ))
                : Align(
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.videocam_off, size: 64, color: Colors.white24),
                        SizedBox(height: 16),
                        Text(
                          "Waiting for Video...",
                          style: TextStyle(color: Colors.white70, fontSize: 16),
                        ),
                      ],
                    ),
                  ),
          ),
        ),

        // TOP BAR - New Layout
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            child: Container(
              height: 110,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withOpacity(0.8),
                    Colors.black.withOpacity(0.4),
                    Colors.transparent,
                  ],
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // LEFT SECTION: Title + Status
                  Container(
                    width: 120,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Title
                        const Text(
                          "NEMO CONTROLLER",
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: Colors.cyan,
                            letterSpacing: 1.5,
                          ),
                        ),
                        const SizedBox(height: 10),
                        // WiFi Status
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.wifi, color: wifiColor, size: 14),
                            const SizedBox(width: 4),
                            Text(
                              "Wi-Fi $wifiStatus",
                              style: TextStyle(color: wifiColor, fontSize: 10, fontWeight: FontWeight.w500),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        // BT Status
                        GestureDetector(
                          onLongPress: _showBluetoothDevicesDialog,
                          onTap: () {
                            if (!isBluetoothConnected && !_isConnecting) {
                              if (!_permissionsGranted) {
                                _showPermissionDialog();
                              } else if (!_bluetoothEnabled) {
                                _checkBluetoothEnabled();
                              } else {
                                _attemptBluetoothConnection();
                              }
                            }
                          },
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.bluetooth, color: btColor, size: 14),
                              const SizedBox(width: 4),
                              Text(
                                "BLE ${isBluetoothConnected ? 'ON' : 'OFF'}",
                                style: TextStyle(color: btColor, fontSize: 10, fontWeight: FontWeight.w500),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  
                  // CENTER SECTION: Gauges
                  Expanded(
                    child: Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildGauge("SPEED", droneSpeed, 100, "km/h"),
                          const SizedBox(width: 30),
                          _buildGauge("BATTERY", batteryLevel, 100, "%"),
                        ],
                      ),
                    ),
                  ),
                  
                  // RIGHT SECTION: Settings Icon
                  Container(
                    width: 50,
                    alignment: Alignment.topRight,
                    child: GestureDetector(
                      onTap: _showIpDialog,
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.transparent,
                        ),
                        child: Icon(
                          Icons.settings,
                          color: Colors.cyan,
                          size: 28,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // LEFT JOYSTICK (Floating)
        Positioned(
          left: 20,
          bottom: 30,
          child: _buildFloatingJoystick("THROTTLE\nYAW", "THROTTLE_YAW", controlsEnabled),
        ),

        // RIGHT JOYSTICK (Floating)
        Positioned(
          right: 20,
          bottom: 30,
          child: _buildFloatingJoystick("PITCH\nROLL", "PITCH_ROLL", controlsEnabled),
        ),

        // CAMERA CONTROLS (Floating - Bottom Center)
        Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 80),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _floatingArrow(Icons.arrow_upward, "up", controlsEnabled),
                const SizedBox(width: 10),
                _floatingArrow(Icons.arrow_back, "left", controlsEnabled),
                const SizedBox(width: 10),
                _floatingArrow(Icons.arrow_forward, "right", controlsEnabled),
                const SizedBox(width: 10),
                _floatingArrow(Icons.arrow_downward, "down", controlsEnabled),
              ],
            ),
          ),
        ),

        // BOTTOM CONTROL BUTTONS (Floating - Bottom Center)
        Align(
          alignment: Alignment.bottomCenter,
          child: Container(
            margin: const EdgeInsets.only(bottom: 20),
            width: MediaQuery.of(context).size.width * 0.5,
            constraints: const BoxConstraints(maxWidth: 600, minWidth: 320),
            height: 50,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _buildFloatingControlButton(
                  "STANDBY",
                  controlsEnabled && isFlying == false ? Colors.cyan : Colors.grey[800]!,
                  controlsEnabled && isFlying == false ? () {} : null,
                  isFlying == false && controlsEnabled,
                ),
                _buildFloatingControlButton(
                  "FLYING",
                  controlsEnabled && isFlying == true ? Colors.cyan : Colors.grey[800]!,
                  controlsEnabled && isFlying == true ? () {} : null,
                  isFlying == true && controlsEnabled,
                ),
                _buildFloatingControlButton(
                  isFlying ? "LAND" : "TAKE OFF",
                  controlsEnabled ? (isFlying ? Colors.red : Colors.cyan) : Colors.grey,
                  controlsEnabled
                      ? () {
                          setState(() => isFlying = !isFlying);
                          _sendBluetoothCommand({"command": isFlying ? "takeoff" : "land"});
                        }
                      : null,
                  false,
                ),
                _buildFloatingControlButton(
                  "360°",
                  controlsEnabled ? Colors.orange : Colors.grey,
                  controlsEnabled ? () => _sendBluetoothCommand({"command": "camera360"}) : null,
                  false,
                ),
              ],
            ),
          ),
        ),

      ],
    ),
  );
}

Widget _buildFloatingControlButton(String label, Color color, VoidCallback? onPressed, bool isActive) {
  final bool isDisabled = onPressed == null;
  final bool isOutlineStyle = label == "STANDBY" || label == "FLYING";
  final bool isLand = label == "LAND" || label == "TAKE OFF";
  final bool is360 = label == "360°";
  
  Color bgColor;
  Color textColor;
  Color borderColor;
  
  if (isDisabled) {
    bgColor = Colors.grey[800]!.withOpacity(0.7);
    textColor = Colors.white54;
    borderColor = Colors.grey[700]!;
  } else if (isOutlineStyle) {
    bgColor = isActive ? Colors.cyan.withOpacity(0.2) : Colors.grey[900]!.withOpacity(0.8);
    textColor = isActive ? Colors.cyan : Colors.white;
    borderColor = isActive ? Colors.cyan : Colors.white54;
  } else if (isLand) {
    bgColor = Colors.red;
    textColor = Colors.white;
    borderColor = Colors.red;
  } else if (is360) {
    bgColor = Colors.orange;
    textColor = Colors.white;
    borderColor = Colors.orange;
  } else {
    bgColor = color.withOpacity(0.9);
    textColor = Colors.black;
    borderColor = color;
  }
  
  return Expanded(
    child: Container(
      height: 40,
      margin: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.4),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: borderColor, width: isOutlineStyle ? 1.5 : 0),
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: textColor,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Widget _buildGauge(String label, double value, double max, String unit) {
  return Container(
    width: 85,
    height: 85,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: Colors.black.withOpacity(0.4),
      border: Border.all(color: Colors.grey[800]!, width: 2),
      boxShadow: [],
    ),
    child: SfRadialGauge(
      axes: [
        RadialAxis(
          minimum: 0,
          maximum: max,
          startAngle: 135,
          endAngle: 45,
          showLabels: false,
          showTicks: true,
          interval: max / 5, // Major ticks every 20 units (0, 20, 40...)
          axisLineStyle: const AxisLineStyle(
            thickness: 0,
            color: Colors.transparent,
          ),
          majorTickStyle: MajorTickStyle(
            length: 8, 
            thickness: 2.5, 
            color: Colors.grey[600]!
          ),
          minorTicksPerInterval: 3,
          minorTickStyle: MinorTickStyle(
            length: 5, 
            thickness: 1, 
            color: Colors.grey[800]!,
          ),
          pointers: [
            NeedlePointer(
              value: value,
              needleLength: 0.65,
              needleStartWidth: 0.5,
              needleEndWidth: 1.5,
              needleColor: Colors.cyan,
              knobStyle: const KnobStyle(
                knobRadius: 0.05, 
                color: Colors.cyan,
                borderColor: Colors.transparent,
              ),
              tailStyle: const TailStyle(
                length: 0.15, 
                width: 1.5,
                color: Colors.cyan
              ),
            ),
          ],
          annotations: [
            // Label (SPEED/BATTERY) - Top Center
            GaugeAnnotation(
              angle: 270,
              positionFactor: 0.4,
              widget: Text(
                label,
                style: TextStyle(
                  color: Colors.grey[500],
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.0,
                ),
              ),
            ),
            // Value and Unit - Bottom Center
            GaugeAnnotation(
              angle: 90,
              positionFactor: 0.6,
              widget: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    "${value.toInt()}",
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Colors.cyan, // Changed to Cyan as requested
                      shadows: [
                        Shadow(color: Colors.cyan, blurRadius: 8),
                      ],
                    ),
                  ),
                  Text(
                    unit,
                    style: TextStyle(
                      fontSize: 9, 
                      color: Colors.grey[500],
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            )
          ],
        )
      ],
    ),
  );
}

Widget _buildFloatingJoystick(String label, String type, bool enabled) {
  final Color color = enabled ? Colors.cyan : Colors.grey;
  final List<String> labelParts = label.split('\n');
  final String topLabel = labelParts.isNotEmpty ? labelParts[0] : '';
  final String bottomLabel = labelParts.length > 1 ? labelParts[1] : '';
  
  return Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      // Top label
      Text(
        topLabel,
        style: TextStyle(
          color: color.withOpacity(0.8),
          fontSize: 9,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.5,
        ),
      ),
      const SizedBox(height: 4),
      // Joystick with decorative rings
      Container(
        width: 140,
        height: 140,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withOpacity(0.5),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.6),
              blurRadius: 25,
              spreadRadius: 5,
            ),
            BoxShadow(
              color: color.withOpacity(0.15),
              blurRadius: 20,
              spreadRadius: -5,
            ),
          ],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            // Outer decorative ring with tick marks
            CustomPaint(
              size: const Size(140, 140),
              painter: _JoystickRingPainter(color: color, enabled: enabled),
            ),
            // Middle ring
            Container(
              width: 110,
              height: 110,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: color.withOpacity(0.4), width: 1),
              ),
            ),
            // Inner joystick area
            Container(
              width: 90,
              height: 90,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.black.withOpacity(0.7),
                border: Border.all(color: color.withOpacity(0.6), width: 2),
              ),
              child: Center(
                child: Joystick(
                  mode: JoystickMode.all,
                  period: const Duration(milliseconds: 50),
                  listener: enabled
                      ? (details) {
                          _sendBluetoothCommand({
                            "command": "joystick",
                            "type": type,
                            "x": double.parse(details.x.toStringAsFixed(4)),
                            "y": double.parse(details.y.toStringAsFixed(4)),
                          });
                        }
                      : (_) {},
                  base: Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.transparent,
                    ),
                  ),
                  stick: Container(
                    width: 50,
                    height: 50,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                          colors: [Colors.grey[300]!, Colors.grey[400]!],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.5),
                          blurRadius: 10,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 4),
      // Bottom label
      Text(
        bottomLabel,
        style: TextStyle(
          color: color.withOpacity(0.8),
          fontSize: 9,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.5,
        ),
      ),
    ],
  );
}

Widget _floatingArrow(IconData icon, String direction, bool enabled) {
  return InkWell(
    onTap: enabled ? () => _sendBluetoothCommand({"command": "camera", "dir": direction}) : null,
    borderRadius: BorderRadius.circular(20),
    child: Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      child: Icon(
        icon,
        color: enabled ? Colors.cyan : Colors.grey.withOpacity(0.5),
        size: 28,
        shadows: enabled ? [
          Shadow(
             color: Colors.cyan.withOpacity(0.8),
             blurRadius: 10,
          )
        ] : null,
      ),
    ),
  );
}
}

// Custom painter for joystick ring decorations
class _JoystickRingPainter extends CustomPainter {
  final Color color;
  final bool enabled;

  _JoystickRingPainter({required this.color, required this.enabled});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    // Outer solid circle (extended to cover arrows) - REMOVED as requested
    // final outerRadius = size.width / 2 - 5; 

    // final ringPaint = Paint()
    //   ..color = Colors.grey.withOpacity(0.4)
    //   ..style = PaintingStyle.stroke
    //   ..strokeWidth = 2;
      
    // canvas.drawCircle(center, outerRadius, ringPaint);

    // Draw Cardinal Arrows (inside the outer ring)
    final arrowPaint = Paint()
      ..color = Colors.grey[600]!
      ..style = PaintingStyle.fill;
      
    final arrowRadius = size.width / 2 - 20; // Position arrows without outer ring
      
    _drawArrow(canvas, center, arrowRadius, 0, arrowPaint);    // Right
    _drawArrow(canvas, center, arrowRadius, pi/2, arrowPaint); // Down
    _drawArrow(canvas, center, arrowRadius, pi, arrowPaint);   // Left
    _drawArrow(canvas, center, arrowRadius, 3*pi/2, arrowPaint); // Up
  }
  
  void _drawArrow(Canvas canvas, Offset center, double radius, double angle, Paint paint) {
     canvas.save();
     double x = center.dx + radius * cos(angle) * 1.05; // Push out slightly
     double y = center.dy + radius * sin(angle) * 1.05;
     canvas.translate(x, y);
     canvas.rotate(angle);
     
     Path path = Path();
     path.moveTo(-4, -4);
     path.lineTo(4, 0);
     path.lineTo(-4, 4);
     path.close();
     
     canvas.drawPath(path, paint);
     canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}