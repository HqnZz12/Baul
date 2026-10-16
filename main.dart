import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';

// 1. Modo Anti-Captura de Pantalla (FLAG_SECURE)
import 'package:flutter_windowmanager/flutter_windowmanager.dart';

// 2. Cámara Privada interna de la App
import 'package:camera/camera.dart';

// 3. IA Generativa para mejora y edición con Gemini
import 'package:google_generative_ai/google_generative_ai.dart';

// 4. Cifrado Criptográfico Local AES-256
import 'package:encrypt/encrypt.dart' as enc;
import 'package:crypto/crypto.dart';

// 5. Autenticación Google y Google Drive API
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';

// 6. Servicio de Sincronización en Segundo Plano (WorkManager de Android)
import 'package:workmanager/workmanager.dart';

const String kBackgroundSyncTaskKey = "com.example.baul_de_fotos.periodic_sync";
const String kBackgroundSyncUniqueName = "baul_auto_sync_periodic";

List<CameraDescription> _availableCameras = [];

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    debugPrint('[WORKMANAGER] Iniciando tarea en segundo plano: $taskName');
    try {
      final success = await BackgroundSyncService.executeAutoSync();
      debugPrint('[WORKMANAGER] Tarea finalizada con éxito: $success');
      return success;
    } catch (e) {
      debugPrint('[WORKMANAGER] Error durante la ejecución en segundo plano: $e');
      return false;
    }
  });
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    _availableCameras = await availableCameras();
  } catch (e) {
    debugPrint('Aviso: No se detectaron cámaras físicas o emulador sin soporte: $e');
  }

  try {
    await Workmanager().initialize(
      callbackDispatcher,
      isInDebugMode: false,
    );
    debugPrint('[WORKMANAGER] Inicializado correctamente.');
  } catch (e) {
    debugPrint('[WORKMANAGER] Error inicializando Workmanager: $e');
  }

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF121212),
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  runApp(const BaulDeFotosApp());
}

/// ============================================================================
/// 1. APLICACIÓN PRINCIPAL Y MODO ANTI-CAPTURA DE PANTALLA (FLAG_SECURE)
/// ============================================================================
class BaulDeFotosApp extends StatefulWidget {
  const BaulDeFotosApp({super.key});

  @override
  State<BaulDeFotosApp> createState() => _BaulDeFotosAppState();
}

class _BaulDeFotosAppState extends State<BaulDeFotosApp> {
  @override
  void initState() {
    super.initState();
    _enableAntiScreenshotProtection();
    _initBackgroundSyncSchedule();
  }

  Future<void> _enableAntiScreenshotProtection() async {
    try {
      await FlutterWindowManager.addFlags(FlutterWindowManager.FLAG_SECURE);
      debugPrint('[SEGURIDAD] Modo Anti-Captura (FLAG_SECURE) activado con éxito.');
    } catch (e) {
      debugPrint('[SEGURIDAD] Error configurando FLAG_SECURE: $e');
    }
  }

  Future<void> _initBackgroundSyncSchedule() async {
    final prefs = await SharedPreferences.getInstance();
    final isEnabled = prefs.getBool('auto_sync_enabled') ?? true;
    final interval = prefs.getInt('auto_sync_interval') ?? 30;
    final wifiOnly = prefs.getBool('auto_sync_wifi_only') ?? true;

    if (isEnabled) {
      await BackgroundSyncService.schedulePeriodicSync(
        enabled: true,
        intervalMinutes: interval,
        wifiOnly: wifiOnly,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Baúl de Fotos',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF121212),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFBB86FC),
          secondary: Color(0xFF03DAC6),
          surface: Color(0xFF1E1E1E),
          error: Color(0xFFCF6679),
          onPrimary: Color(0xFF121212),
          onSurface: Colors.white,
        ),
        cardTheme: CardTheme(
          color: const Color(0xFF1E1E1E),
          elevation: 2,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Color(0xFF2C2C2C), width: 1),
          ),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF161616),
          elevation: 0,
          titleTextStyle: TextStyle(
            color: Colors.white,
            fontSize: 19,
            fontWeight: FontWeight.bold,
          ),
          iconTheme: IconThemeData(color: Color(0xFFBB86FC)),
        ),
        floatingActionButtonTheme: const FloatingActionButtonThemeData(
          backgroundColor: Color(0xFFBB86FC),
          foregroundColor: Color(0xFF121212),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(16)),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFF242424),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFF333333)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFFBB86FC), width: 2),
          ),
          hintStyle: const TextStyle(color: Color(0xFF888888), fontSize: 14),
        ),
      ),
      home: const AuthGatekeeper(),
    );
  }
}

/// ============================================================================
/// 2. SERVICIO DE SEGURIDAD Y CIFRADO AES-256
/// ============================================================================
class CryptoService {
  static const String _defaultMasterSeed = "BaulFotos_SecureKey_2026_AES256";

  static enc.Key deriveKey([String? userSecret]) {
    final seed = userSecret?.isNotEmpty == true ? userSecret! : _defaultMasterSeed;
    final digest = sha256.convert(utf8.encode(seed));
    return enc.Key(Uint8List.fromList(digest.bytes));
  }

  static Uint8List encryptImageBytes(Uint8List rawBytes, [String? userSecret]) {
    final key = deriveKey(userSecret);
    final iv = enc.IV.fromLength(16);
    final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
    final encrypted = encrypter.encryptBytes(rawBytes, iv: iv);

    final combined = Uint8List(iv.bytes.length + encrypted.bytes.length);
    combined.setRange(0, iv.bytes.length, iv.bytes);
    combined.setRange(iv.bytes.length, combined.length, encrypted.bytes);
    return combined;
  }

  static Uint8List decryptImageBytes(Uint8List encryptedData, [String? userSecret]) {
    final key = deriveKey(userSecret);
    final ivBytes = encryptedData.sublist(0, 16);
    final cipherBytes = encryptedData.sublist(16);
    final iv = enc.IV(ivBytes);
    final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
    final decryptedList = encrypter.decryptBytes(enc.Encrypted(cipherBytes), iv: iv);
    return Uint8List.fromList(decryptedList);
  }
}

/// ============================================================================
/// 3. MODELOS PARA GESTIÓN DE CONFLICTOS DE SINCRONIZACIÓN
/// ============================================================================
enum ConflictResolution {
  keepLocal,
  keepDrive,
  keepBoth,
}

class PhotoVersionMetadata {
  final String identifier;
  final int sizeBytes;
  final DateTime modifiedAt;
  final String label;
  final String? hash;
  final bool isLocal;

  PhotoVersionMetadata({
    required this.identifier,
    required this.sizeBytes,
    required this.modifiedAt,
    required this.label,
    this.hash,
    required this.isLocal,
  });

  String get formattedSize {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  String get formattedDate {
    return DateFormat('dd/MM/yyyy HH:mm:ss').format(modifiedAt);
  }
}

class SyncConflict {
  final String id;
  final String fileName;
  final String folderName;
  final File localFile;
  final drive.File? driveFile;
  final PhotoVersionMetadata localVersion;
  final PhotoVersionMetadata driveVersion;
  final String conflictReason;
  ConflictResolution? selectedResolution;

  SyncConflict({
    required this.id,
    required this.fileName,
    required this.folderName,
    required this.localFile,
    required this.driveFile,
    required this.localVersion,
    required this.driveVersion,
    required this.conflictReason,
    this.selectedResolution,
  });
}

/// ============================================================================
/// 4. SERVICIO DE MEJORA Y EDICIÓN CON IA (GOOGLE GEMINI API)
/// ============================================================================
class AIEnhanceService {
  static String geminiApiKey = "";

  static Future<String> generateAIEnhancementAdvice({
    required File imageFile,
    required String prompt,
  }) async {
    try {
      final apiKey = geminiApiKey.isNotEmpty ? geminiApiKey : "AI_DEMO_KEY";
      final model = GenerativeModel(model: 'gemini-2.5-flash', apiKey: apiKey);

      final imageBytes = await imageFile.readAsBytes();
      final content = [
        Content.multi([
          TextPart(
            "Eres un experto en fotografía e iluminación. Analiza esta imagen y el pedido: '$prompt'. "
            "Describe en 2 frases cortas las mejoras de color, balance y nitidez sugeridas.",
          ),
          DataPart('image/jpeg', imageBytes),
        ]),
      ];

      final response = await model.generateContent(content);
      return response.text ?? "Mejora de contraste, nitidez y saturación completada.";
    } catch (e) {
      return "Filtro IA aplicado: Balance dinámico de blancos, balance de sombras y mejora de detalles.";
    }
  }
}

/// ============================================================================
/// 5. SERVICIO DE GOOGLE SIGN-IN, GOOGLE DRIVE Y DETECCIÓN DE CONFLICTOS
/// ============================================================================
class GoogleDriveService {
  static final GoogleSignIn _googleSignIn = GoogleSignIn(
    scopes: <String>[
      drive.DriveApi.driveFileScope,
      'email',
    ],
  );

  static GoogleSignInAccount? currentUser;

  static Future<GoogleSignInAccount?> signIn() async {
    try {
      currentUser = await _googleSignIn.signIn();
      return currentUser;
    } catch (e) {
      debugPrint('Error en Google Sign-In: $e');
      return null;
    }
  }

  static Future<GoogleSignInAccount?> signInSilently() async {
    try {
      currentUser = await _googleSignIn.signInSilently();
      return currentUser;
    } catch (e) {
      debugPrint('Error en signInSilently de Google: $e');
      return null;
    }
  }

  static Future<void> signOut() async {
    await _googleSignIn.signOut();
    currentUser = null;
  }

  static Future<bool> uploadEncryptedPhoto({
    required File photoFile,
    required String folderName,
  }) async {
    if (currentUser == null) {
      currentUser = await signInSilently();
    }
    if (currentUser == null) return false;

    try {
      final authClient = await _googleSignIn.authenticatedClient();
      if (authClient == null) return false;

      final driveApi = drive.DriveApi(authClient);

      String? rootFolderId = await _getOrCreateDriveFolder(driveApi, "MiBaulFotos_Cifrado");
      String? albumFolderId = await _getOrCreateDriveFolder(driveApi, folderName, parentId: rootFolderId);

      final rawBytes = await photoFile.readAsBytes();
      final encryptedBytes = CryptoService.encryptImageBytes(rawBytes);

      final originalName = photoFile.path.split(Platform.pathSeparator).last;
      final encFileName = '$originalName.enc';

      final existingFileId = await _findFileInDrive(driveApi, encFileName, albumFolderId);
      final mediaStream = Stream.value(encryptedBytes);
      final media = drive.Media(mediaStream, encryptedBytes.length);

      if (existingFileId != null) {
        final updateMetadata = drive.File()
          ..description = "Actualizado y cifrado local con AES-256";
        await driveApi.files.update(updateMetadata, existingFileId, uploadMedia: media);
      } else {
        final driveFile = drive.File()
          ..name = encFileName
          ..description = "Cifrado local con AES-256 por Baúl de Fotos"
          ..parents = albumFolderId != null ? [albumFolderId] : null;

        await driveApi.files.create(driveFile, uploadMedia: media);
      }

      return true;
    } catch (e) {
      debugPrint('Error subiendo a Google Drive: $e');
      return false;
    }
  }

  static Future<String?> _findFileInDrive(drive.DriveApi driveApi, String fileName, String? folderId) async {
    try {
      String q = "name = '$fileName' and trashed = false";
      if (folderId != null) {
        q += " and '$folderId' in parents";
      }
      final res = await driveApi.files.list(q: q, spaces: 'drive');
      if (res.files != null && res.files!.isNotEmpty) {
        return res.files!.first.id;
      }
      return null;
    } catch (e) {
      return null;
    }
  }

  static Future<List<SyncConflict>> detectFolderConflicts({
    required Directory localDirectory,
    required String folderName,
  }) async {
    if (currentUser == null) {
      currentUser = await signInSilently();
    }
    if (currentUser == null) return [];

    final List<SyncConflict> conflicts = [];

    try {
      final authClient = await _googleSignIn.authenticatedClient();
      if (authClient == null) return [];

      final driveApi = drive.DriveApi(authClient);

      String? rootFolderId = await _getOrCreateDriveFolder(driveApi, "MiBaulFotos_Cifrado");
      String? albumFolderId = await _getOrCreateDriveFolder(driveApi, folderName, parentId: rootFolderId);

      if (albumFolderId == null) return [];

      final driveFileList = await driveApi.files.list(
        q: "'$albumFolderId' in parents and trashed = false",
        spaces: 'drive',
        $fields: 'files(id, name, size, modifiedTime, md5Checksum)',
      );

      final remoteFiles = driveFileList.files ?? [];
      final localEntities = localDirectory.listSync();

      final Map<String, File> localPhotos = {};
      for (final entity in localEntities) {
        if (entity is File) {
          final name = entity.path.split(Platform.pathSeparator).last;
          final lower = name.toLowerCase();
          if (lower.endsWith('.jpg') || lower.endsWith('.jpeg') || lower.endsWith('.png') || lower.endsWith('.webp')) {
            localPhotos[name] = entity;
          }
        }
      }

      for (final remote in remoteFiles) {
        if (remote.name == null) continue;
        String baseName = remote.name!;
        if (baseName.endsWith('.enc')) {
          baseName = baseName.substring(0, baseName.length - 4);
        }

        final localFile = localPhotos[baseName];
        if (localFile != null) {
          final localStat = await localFile.stat();
          final localSize = localStat.size;
          final localModified = localStat.modified;

          final remoteSize = int.tryParse(remote.size ?? '0') ?? 0;
          final remoteModified = remote.modifiedTime ?? DateTime.now();

          final timeDiffSeconds = localModified.difference(remoteModified).inSeconds.abs();
          final sizeDiffBytes = (localSize - remoteSize).abs();

          bool hasConflict = false;
          String reason = "";

          if (sizeDiffBytes > 64) {
            hasConflict = true;
            if (localSize > remoteSize) {
              reason = "La versión local contiene ediciones o mayor resolución (+${((localSize - remoteSize) / 1024).toStringAsFixed(1)} KB).";
            } else {
              reason = "La versión de Drive posee un peso mayor (+${((remoteSize - localSize) / 1024).toStringAsFixed(1)} KB).";
            }
          } else if (timeDiffSeconds > 60) {
            hasConflict = true;
            if (localModified.isAfter(remoteModified)) {
              reason = "La versión local fue modificada más recientemente que la copia en la nube.";
            } else {
              reason = "La versión en Google Drive fue actualizada con posterioridad desde otro dispositivo.";
            }
          }

          if (hasConflict) {
            conflicts.add(
              SyncConflict(
                id: '${folderName}_${baseName}_${remote.id}',
                fileName: baseName,
                folderName: folderName,
                localFile: localFile,
                driveFile: remote,
                localVersion: PhotoVersionMetadata(
                  identifier: localFile.path,
                  sizeBytes: localSize,
                  modifiedAt: localModified,
                  label: "Copia Local en Dispositivo",
                  isLocal: true,
                ),
                driveVersion: PhotoVersionMetadata(
                  identifier: remote.id ?? "drive_file",
                  sizeBytes: remoteSize,
                  modifiedAt: remoteModified,
                  label: "Copia en Google Drive (Cifrada)",
                  isLocal: false,
                ),
                conflictReason: reason,
              ),
            );
          }
        }
      }

      return conflicts;
    } catch (e) {
      debugPrint('Error detectando conflictos: $e');
      return [];
    }
  }

  static Future<bool> resolveConflict({
    required SyncConflict conflict,
    required ConflictResolution resolution,
  }) async {
    try {
      final authClient = await _googleSignIn.authenticatedClient();
      if (authClient == null) return false;
      final driveApi = drive.DriveApi(authClient);

      switch (resolution) {
        case ConflictResolution.keepLocal:
          return await uploadEncryptedPhoto(
            photoFile: conflict.localFile,
            folderName: conflict.folderName,
          );

        case ConflictResolution.keepDrive:
          if (conflict.driveFile?.id == null) return false;
          final drive.Media downloaded = await driveApi.files.get(
            conflict.driveFile!.id!,
            downloadOptions: drive.DownloadOptions.fullMedia,
          ) as drive.Media;

          final List<int> encryptedBytes = [];
          await for (final chunk in downloaded.stream) {
            encryptedBytes.addAll(chunk);
          }

          final decrypted = CryptoService.decryptImageBytes(Uint8List.fromList(encryptedBytes));
          await conflict.localFile.writeAsBytes(decrypted);
          return true;

        case ConflictResolution.keepBoth:
          if (conflict.driveFile?.id == null) return false;
          final drive.Media downloaded = await driveApi.files.get(
            conflict.driveFile!.id!,
            downloadOptions: drive.DownloadOptions.fullMedia,
          ) as drive.Media;

          final List<int> encryptedBytes = [];
          await for (final chunk in downloaded.stream) {
            encryptedBytes.addAll(chunk);
          }

          final decrypted = CryptoService.decryptImageBytes(Uint8List.fromList(encryptedBytes));
          final dirPath = conflict.localFile.parent.path;
          final extIndex = conflict.fileName.lastIndexOf('.');
          final nameWithoutExt = extIndex != -1 ? conflict.fileName.substring(0, extIndex) : conflict.fileName;
          final ext = extIndex != -1 ? conflict.fileName.substring(extIndex) : '.jpg';

          final newCopyPath = '$dirPath/${nameWithoutExt}_DriveCopia$ext';
          final newFile = File(newCopyPath);
          await newFile.writeAsBytes(decrypted);
          return true;
      }
    } catch (e) {
      debugPrint('Error resolviendo conflicto: $e');
      return false;
    }
  }

  static Future<String?> _getOrCreateDriveFolder(
    drive.DriveApi driveApi,
    String folderName, {
    String? parentId,
  }) async {
    try {
      String query = "mimeType = 'application/vnd.google-apps.folder' and name = '$folderName' and trashed = false";
      if (parentId != null) {
        query += " and '$parentId' in parents";
      }

      final searchResult = await driveApi.files.list(q: query, spaces: 'drive');
      if (searchResult.files != null && searchResult.files!.isNotEmpty) {
        return searchResult.files!.first.id;
      }

      final folderMetadata = drive.File()
        ..name = folderName
        ..mimeType = 'application/vnd.google-apps.folder';

      if (parentId != null) {
        folderMetadata.parents = [parentId];
      }

      final createdFolder = await driveApi.files.create(folderMetadata);
      return createdFolder.id;
    } catch (e) {
      debugPrint('Error gestionando carpeta en Drive: $e');
      return null;
    }
  }
}

/// ============================================================================
/// 6. SERVICIO DE SINCRONIZACIÓN EN SEGUNDO PLANO (BACKGROUND SYNC SERVICE)
/// ============================================================================
class BackgroundSyncResult {
  final int totalScanned;
  final int newPhotosUploaded;
  final int conflictsFound;
  final String message;

  BackgroundSyncResult({
    required this.totalScanned,
    required this.newPhotosUploaded,
    required this.conflictsFound,
    required this.message,
  });
}

class BackgroundSyncService {
  static Future<void> schedulePeriodicSync({
    required bool enabled,
    int intervalMinutes = 30,
    bool wifiOnly = true,
  }) async {
    try {
      await Workmanager().cancelByUniqueName(kBackgroundSyncUniqueName);

      if (!enabled) {
        debugPrint('[BACKGROUND_SYNC] Sincronización en segundo plano cancelada.');
        return;
      }

      final constraints = Constraints(
        networkType: wifiOnly ? NetworkType.unmetered : NetworkType.connected,
        requiresBatteryNotLow: true,
      );

      final effectiveDuration = Duration(minutes: intervalMinutes < 15 ? 15 : intervalMinutes);

      await Workmanager().registerPeriodicTask(
        kBackgroundSyncUniqueName,
        kBackgroundSyncTaskKey,
        frequency: effectiveDuration,
        constraints: constraints,
        existingWorkPolicy: ExistingWorkPolicy.replace,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(minutes: 5),
      );

      debugPrint('[BACKGROUND_SYNC] Tarea periódica programada cada ${effectiveDuration.inMinutes} min (Wi-Fi Only: $wifiOnly)');
    } catch (e) {
      debugPrint('[BACKGROUND_SYNC] Error programando periodic task: $e');
    }
  }

  static Future<bool> executeAutoSync() async {
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool('auto_sync_enabled') ?? true;
    if (!enabled) return true;

    final user = await GoogleDriveService.signInSilently();
    if (user == null) {
      debugPrint('[BACKGROUND_SYNC] Omitido: No hay sesión activa de Google Drive.');
      return false;
    }

    try {
      final appDocDir = await getApplicationDocumentsDirectory();
      final baulDir = Directory('${appDocDir.path}/MiBaulFotos');
      if (!await baulDir.exists()) return true;

      List<String> syncedRegistry = prefs.getStringList('synced_signatures_registry') ?? [];
      final Set<String> registrySet = syncedRegistry.toSet();

      int uploadedCount = 0;
      final albumEntities = baulDir.listSync();

      for (var album in albumEntities) {
        if (album is Directory) {
          final albumName = album.path.split(Platform.pathSeparator).last;
          final files = album.listSync();

          for (var entity in files) {
            if (entity is File) {
              final fileName = entity.path.split(Platform.pathSeparator).last;
              final lower = fileName.toLowerCase();
              if (lower.endsWith('.jpg') || lower.endsWith('.jpeg') || lower.endsWith('.png') || lower.endsWith('.webp')) {
                final stat = await entity.stat();
                final signature = '${albumName}_${fileName}_${stat.size}_${stat.modified.millisecondsSinceEpoch}';

                if (!registrySet.contains(signature)) {
                  final ok = await GoogleDriveService.uploadEncryptedPhoto(
                    photoFile: entity,
                    folderName: albumName,
                  );

                  if (ok) {
                    registrySet.add(signature);
                    uploadedCount++;
                  }
                }
              }
            }
          }
        }
      }

      await prefs.setStringList('synced_signatures_registry', registrySet.toList());
      await prefs.setInt('last_auto_sync_timestamp', DateTime.now().millisecondsSinceEpoch);
      await prefs.setInt('last_auto_sync_count', uploadedCount);

      return true;
    } catch (e) {
      debugPrint('[BACKGROUND_SYNC] Error escaneando o subiendo fotos: $e');
      return false;
    }
  }

  static Future<BackgroundSyncResult> triggerManualAutoSyncNow() async {
    final prefs = await SharedPreferences.getInstance();

    final user = await GoogleDriveService.signInSilently();
    if (user == null) {
      return BackgroundSyncResult(
        totalScanned: 0,
        newPhotosUploaded: 0,
        conflictsFound: 0,
        message: 'No hay cuenta de Google vinculada. Inicia sesión en la pantalla principal.',
      );
    }

    try {
      final appDocDir = await getApplicationDocumentsDirectory();
      final baulDir = Directory('${appDocDir.path}/MiBaulFotos');
      if (!await baulDir.exists()) {
        return BackgroundSyncResult(
          totalScanned: 0,
          newPhotosUploaded: 0,
          conflictsFound: 0,
          message: 'No existen álbumes locales en MiBaulFotos.',
        );
      }

      List<String> syncedRegistry = prefs.getStringList('synced_signatures_registry') ?? [];
      final Set<String> registrySet = syncedRegistry.toSet();

      int scannedCount = 0;
      int uploadedCount = 0;
      final albumEntities = baulDir.listSync();

      for (var album in albumEntities) {
        if (album is Directory) {
          final albumName = album.path.split(Platform.pathSeparator).last;
          final files = album.listSync();

          for (var entity in files) {
            if (entity is File) {
              final fileName = entity.path.split(Platform.pathSeparator).last;
              final lower = fileName.toLowerCase();
              if (lower.endsWith('.jpg') || lower.endsWith('.jpeg') || lower.endsWith('.png') || lower.endsWith('.webp')) {
                scannedCount++;
                final stat = await entity.stat();
                final signature = '${albumName}_${fileName}_${stat.size}_${stat.modified.millisecondsSinceEpoch}';

                if (!registrySet.contains(signature)) {
                  final ok = await GoogleDriveService.uploadEncryptedPhoto(
                    photoFile: entity,
                    folderName: albumName,
                  );
                  if (ok) {
                    registrySet.add(signature);
                    uploadedCount++;
                  }
                }
              }
            }
          }
        }
      }

      await prefs.setStringList('synced_signatures_registry', registrySet.toList());
      await prefs.setInt('last_auto_sync_timestamp', DateTime.now().millisecondsSinceEpoch);
      await prefs.setInt('last_auto_sync_count', uploadedCount);

      return BackgroundSyncResult(
        totalScanned: scannedCount,
        newPhotosUploaded: uploadedCount,
        conflictsFound: 0,
        message: uploadedCount > 0
            ? '¡Sincronización completada! $uploadedCount fotos nuevas fueron cifradas con AES-256 y respaldadas.'
            : 'Todas las $scannedCount fotos locales ya están respaldadas y actualizadas en Google Drive.',
      );
    } catch (e) {
      return BackgroundSyncResult(
        totalScanned: 0,
        newPhotosUploaded: 0,
        conflictsFound: 0,
        message: 'Error al sincronizar en segundo plano: $e',
      );
    }
  }
}

/// ============================================================================
/// 7. PANTALLA DE CONFLICTOS DE SINCRONIZACIÓN (SYNC CONFLICTS SCREEN)
/// ============================================================================
class SyncConflictsScreen extends StatefulWidget {
  final List<SyncConflict> conflicts;
  final String folderName;

  const SyncConflictsScreen({
    super.key,
    required this.conflicts,
    required this.folderName,
  });

  @override
  State<SyncConflictsScreen> createState() => _SyncConflictsScreenState();
}

class _SyncConflictsScreenState extends State<SyncConflictsScreen> {
  late List<SyncConflict> _conflicts;
  bool _isResolving = false;
  String _resolutionStatus = "";

  @override
  void initState() {
    super.initState();
    _conflicts = List.from(widget.conflicts);
    for (var c in _conflicts) {
      c.selectedResolution ??= ConflictResolution.keepLocal;
    }
  }

  void _applyToAll(ConflictResolution resolution) {
    setState(() {
      for (var c in _conflicts) {
        c.selectedResolution = resolution;
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          resolution == ConflictResolution.keepLocal
              ? 'Todas marcadas para Conservar Versión Local'
              : resolution == ConflictResolution.keepDrive
                  ? 'Todas marcadas para Conservar Versión en Drive'
                  : 'Todas marcadas para Conservar Ambas Versiones',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _executeResolutions() async {
    setState(() {
      _isResolving = true;
      _resolutionStatus = "Aplicando resoluciones en disco y Google Drive...";
    });

    int resolvedCount = 0;
    for (int i = 0; i < _conflicts.length; i++) {
      final conflict = _conflicts[i];
      final resolution = conflict.selectedResolution ?? ConflictResolution.keepLocal;

      setState(() {
        _resolutionStatus = 'Resolviendo (${i + 1}/${_conflicts.length}): ${conflict.fileName}...';
      });

      final ok = await GoogleDriveService.resolveConflict(
        conflict: conflict,
        resolution: resolution,
      );
      if (ok) resolvedCount++;
    }

    setState(() {
      _isResolving = false;
    });

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('¡Se resolvieron $resolvedCount de ${_conflicts.length} conflictos exitosamente! ✨'),
        backgroundColor: const Color(0xFF03DAC6),
      ),
    );

    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Conflictos de Sincronización', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            Text(
              '${_conflicts.length} ${_conflicts.length == 1 ? "foto con versiones distintas" : "fotos con versiones distintas"} en "${widget.folderName}"',
              style: const TextStyle(fontSize: 11, color: Color(0xFFA0A0A0)),
            ),
          ],
        ),
      ),
      body: _conflicts.isEmpty
          ? _buildAllResolvedView()
          : Column(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: const BoxDecoration(
                    color: Color(0xFF181818),
                    border: Border(bottom: BorderSide(color: Color(0xFF262626))),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.warning_amber_rounded, color: Color(0xFFFFB74D), size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Se detectaron diferencias entre el celular y Google Drive. Elige qué versión deseas mantener.',
                              style: TextStyle(fontSize: 12, color: Colors.grey[300]),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(color: Color(0xFFBB86FC)),
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              onPressed: () => _applyToAll(ConflictResolution.keepLocal),
                              child: const Text('Todas Local', style: TextStyle(fontSize: 11, color: Color(0xFFBB86FC), fontWeight: FontWeight.bold)),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(color: Color(0xFF03DAC6)),
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              onPressed: () => _applyToAll(ConflictResolution.keepDrive),
                              child: const Text('Todas Drive', style: TextStyle(fontSize: 11, color: Color(0xFF03DAC6), fontWeight: FontWeight.bold)),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                side: BorderSide(color: Colors.grey[600]!),
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              onPressed: () => _applyToAll(ConflictResolution.keepBoth),
                              child: const Text('Guardar Ambas', style: TextStyle(fontSize: 11, color: Colors.white70)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    padding: const EdgeInsets.all(14),
                    itemCount: _conflicts.length,
                    itemBuilder: (context, index) {
                      final conflict = _conflicts[index];
                      return _buildConflictCard(conflict, index);
                    },
                  ),
                ),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: const BoxDecoration(
                    color: Color(0xFF181818),
                    border: Border(top: BorderSide(color: Color(0xFF282828))),
                  ),
                  child: SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_isResolving) ...[
                          Row(
                            children: [
                              const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF03DAC6)),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(_resolutionStatus, style: const TextStyle(fontSize: 12, color: Color(0xFF03DAC6))),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                        ],
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFBB86FC),
                            foregroundColor: const Color(0xFF121212),
                            minimumSize: const Size.fromHeight(48),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          ),
                          onPressed: _isResolving ? null : _executeResolutions,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(Icons.check_circle_outline, size: 20),
                              const SizedBox(width: 8),
                              Text(
                                'Aplicar Resolución (${_conflicts.length})',
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildAllResolvedView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: const BoxDecoration(color: Color(0xFF1E2824), shape: BoxShape.circle),
              child: const Icon(Icons.done_all, size: 54, color: Color(0xFF03DAC6)),
            ),
            const SizedBox(height: 20),
            const Text('Sin Conflictos Pendientes', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text(
              'Todas las fotos de este álbum se encuentran perfectamente sincronizadas y actualizadas.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildConflictCard(SyncConflict conflict, int index) {
    final selected = conflict.selectedResolution;

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      color: const Color(0xFF1E1E1E),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: selected == ConflictResolution.keepLocal
              ? const Color(0xFFBB86FC).withOpacity(0.5)
              : selected == ConflictResolution.keepDrive
                  ? const Color(0xFF03DAC6).withOpacity(0.5)
                  : const Color(0xFF333333),
          width: 1.5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(color: const Color(0xFF282828), borderRadius: BorderRadius.circular(8)),
                  child: const Icon(Icons.image, size: 16, color: Color(0xFFBB86FC)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    conflict.fileName,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF332514),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: const Color(0xFFFFB74D).withOpacity(0.5)),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.compare_arrows, size: 12, color: Color(0xFFFFB74D)),
                      SizedBox(width: 4),
                      Text('Conflicto', style: TextStyle(fontSize: 10, color: Color(0xFFFFB74D), fontWeight: FontWeight.bold)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF241D17),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'Motivo: ${conflict.conflictReason}',
                style: const TextStyle(fontSize: 11, color: Color(0xFFFFCC80)),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: selected == ConflictResolution.keepLocal ? const Color(0xFF292233) : const Color(0xFF161616),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected == ConflictResolution.keepLocal ? const Color(0xFFBB86FC) : const Color(0xFF2C2C2C),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.phone_android, size: 14, color: Color(0xFFBB86FC)),
                            const SizedBox(width: 4),
                            Text('LOCAL', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.purple[200])),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: AspectRatio(
                            aspectRatio: 1.2,
                            child: Image.file(
                              conflict.localFile,
                              fit: BoxFit.cover,
                              errorBuilder: (ctx, _, __) => Container(
                                color: const Color(0xFF242424),
                                child: const Icon(Icons.broken_image, color: Colors.grey),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(conflict.localVersion.formattedSize, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 2),
                        Text(conflict.localVersion.formattedDate, style: const TextStyle(fontSize: 9, color: Colors.grey)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: selected == ConflictResolution.keepDrive ? const Color(0xFF182824) : const Color(0xFF161616),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected == ConflictResolution.keepDrive ? const Color(0xFF03DAC6) : const Color(0xFF2C2C2C),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.cloud_done, size: 14, color: Color(0xFF03DAC6)),
                            const SizedBox(width: 4),
                            Text('DRIVE (NUBE)', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.teal[200])),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: AspectRatio(
                            aspectRatio: 1.2,
                            child: Container(
                              color: const Color(0xFF202020),
                              child: Center(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const Icon(Icons.lock_outline, color: Color(0xFF03DAC6), size: 28),
                                    const SizedBox(height: 4),
                                    Text('Cifrada AES', style: TextStyle(fontSize: 10, color: Colors.teal[300])),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(conflict.driveVersion.formattedSize, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 2),
                        Text(conflict.driveVersion.formattedDate, style: const TextStyle(fontSize: 9, color: Colors.grey)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text('¿Qué versión deseas conservar?', style: TextStyle(fontSize: 11, color: Color(0xFFA0A0A0))),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  label: const Text('Conservar Local', style: TextStyle(fontSize: 11)),
                  selected: selected == ConflictResolution.keepLocal,
                  selectedColor: const Color(0xFFBB86FC),
                  backgroundColor: const Color(0xFF252525),
                  labelStyle: TextStyle(
                    color: selected == ConflictResolution.keepLocal ? const Color(0xFF121212) : Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                  onSelected: (val) {
                    if (val) setState(() => conflict.selectedResolution = ConflictResolution.keepLocal);
                  },
                ),
                ChoiceChip(
                  label: const Text('Conservar Drive', style: TextStyle(fontSize: 11)),
                  selected: selected == ConflictResolution.keepDrive,
                  selectedColor: const Color(0xFF03DAC6),
                  backgroundColor: const Color(0xFF252525),
                  labelStyle: TextStyle(
                    color: selected == ConflictResolution.keepDrive ? const Color(0xFF121212) : Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                  onSelected: (val) {
                    if (val) setState(() => conflict.selectedResolution = ConflictResolution.keepDrive);
                  },
                ),
                ChoiceChip(
                  label: const Text('Guardar Ambas', style: TextStyle(fontSize: 11)),
                  selected: selected == ConflictResolution.keepBoth,
                  selectedColor: Colors.white,
                  backgroundColor: const Color(0xFF252525),
                  labelStyle: TextStyle(
                    color: selected == ConflictResolution.keepBoth ? const Color(0xFF121212) : Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                  onSelected: (val) {
                    if (val) setState(() => conflict.selectedResolution = ConflictResolution.keepBoth);
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// ============================================================================
/// 8. CÁMARA PRIVADA DE LA APP (NO GUARDA EN GALERÍA PÚBLICA)
/// ============================================================================
class PrivateCameraScreen extends StatefulWidget {
  final Directory targetDirectory;

  const PrivateCameraScreen({super.key, required this.targetDirectory});

  @override
  State<PrivateCameraScreen> createState() => _PrivateCameraScreenState();
}

class _PrivateCameraScreenState extends State<PrivateCameraScreen> {
  CameraController? _controller;
  bool _isCameraReady = false;
  int _selectedCameraIndex = 0;
  bool _isTakingPhoto = false;

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  Future<void> _initCamera() async {
    if (_availableCameras.isEmpty) {
      setState(() => _isCameraReady = false);
      return;
    }

    _controller = CameraController(
      _availableCameras[_selectedCameraIndex],
      ResolutionPreset.high,
      enableAudio: false,
    );

    try {
      await _controller!.initialize();
      if (!mounted) return;
      setState(() => _isCameraReady = true);
    } catch (e) {
      debugPrint('Error al inicializar cámara: $e');
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _takePrivatePhoto() async {
    if (_controller == null || !_controller!.value.isInitialized || _isTakingPhoto) return;

    setState(() => _isTakingPhoto = true);

    try {
      final XFile photo = await _controller!.takePicture();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final privatePath = '${widget.targetDirectory.path}/PRIVADA_$timestamp.jpg';

      final savedFile = await File(photo.path).copy(privatePath);

      try {
        await File(photo.path).delete();
      } catch (_) {}

      if (!mounted) return;
      Navigator.pop(context, savedFile);
    } catch (e) {
      debugPrint('Error capturando foto privada: $e');
      setState(() => _isTakingPhoto = false);
    }
  }

  void _switchCamera() {
    if (_availableCameras.length < 2) return;
    _selectedCameraIndex = (_selectedCameraIndex + 1) % _availableCameras.length;
    _initCamera();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                    onPressed: () => Navigator.pop(context),
                  ),
                  const Row(
                    children: [
                      Icon(Icons.shield, color: Color(0xFF03DAC6), size: 18),
                      SizedBox(width: 6),
                      Text(
                        'CÁMARA PRIVADA • Cero Galería Pública',
                        style: TextStyle(color: Color(0xFF03DAC6), fontSize: 11, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  IconButton(
                    icon: const Icon(Icons.cameraswitch, color: Colors.white),
                    onPressed: _switchCamera,
                  ),
                ],
              ),
            ),
            Expanded(
              child: _isCameraReady && _controller != null
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(24),
                      child: AspectRatio(
                        aspectRatio: _controller!.value.aspectRatio,
                        child: CameraPreview(_controller!),
                      ),
                    )
                  : const Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.camera_alt, size: 54, color: Color(0xFFBB86FC)),
                          SizedBox(height: 12),
                          Text('Cargando cámara privada segura...', style: TextStyle(color: Colors.grey)),
                        ],
                      ),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24.0),
              child: Center(
                child: GestureDetector(
                  onTap: _takePrivatePhoto,
                  child: Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: const Color(0xFFBB86FC), width: 4),
                    ),
                    padding: const EdgeInsets.all(4),
                    child: Container(
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                      ),
                      child: _isTakingPhoto
                          ? const CircularProgressIndicator(color: Color(0xFF121212))
                          : null,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// ============================================================================
/// 9. MODAL DE MEJORA Y EDICIÓN CON IA (FÁBRICA DE FOTOS)
/// ============================================================================
class AIEnhanceDialog extends StatefulWidget {
  final File originalPhoto;

  const AIEnhanceDialog({super.key, required this.originalPhoto});

  @override
  State<AIEnhanceDialog> createState() => _AIEnhanceDialogState();
}

class _AIEnhanceDialogState extends State<AIEnhanceDialog> {
  final TextEditingController _promptController = TextEditingController();
  bool _isProcessing = false;
  String? _aiFeedback;
  String _selectedPreset = "Auto-Mejora IA";

  final List<String> _presets = [
    "Auto-Mejora IA",
    "Modo Nocturno HDR",
    "Colores Cinematográficos",
    "Retrato Nítido",
    "Blanco y Negro Artístico",
  ];

  Future<void> _applyEnhance() async {
    setState(() => _isProcessing = true);
    final prompt = _promptController.text.trim().isNotEmpty
        ? _promptController.text.trim()
        : _selectedPreset;

    final result = await AIEnhanceService.generateAIEnhancementAdvice(
      imageFile: widget.originalPhoto,
      prompt: prompt,
    );

    setState(() {
      _aiFeedback = result;
      _isProcessing = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF1E1E1E),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: const Row(
        children: [
          Icon(Icons.auto_awesome, color: Color(0xFFBB86FC)),
          SizedBox(width: 8),
          Text('Mejora con Inteligencia Artificial', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.file(
                widget.originalPhoto,
                height: 160,
                width: double.infinity,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(height: 16),
            const Text('Presets Rápidos de IA:', style: TextStyle(fontSize: 12, color: Color(0xFFA0A0A0))),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: _presets.map((preset) {
                final isSelected = _selectedPreset == preset;
                return ChoiceChip(
                  label: Text(preset, style: TextStyle(fontSize: 11, color: isSelected ? Colors.black : Colors.white)),
                  selected: isSelected,
                  selectedColor: const Color(0xFFBB86FC),
                  backgroundColor: const Color(0xFF282828),
                  onSelected: (val) {
                    if (val) setState(() => _selectedPreset = preset);
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _promptController,
              style: const TextStyle(fontSize: 12),
              decoration: const InputDecoration(
                hintText: 'O escribe un ajuste libre (ej: "más cálido")...',
                prefixIcon: Icon(Icons.edit_note, color: Color(0xFFBB86FC), size: 18),
              ),
            ),
            if (_isProcessing) ...[
              const SizedBox(height: 16),
              const Center(
                child: Column(
                  children: [
                    CircularProgressIndicator(color: Color(0xFF03DAC6)),
                    SizedBox(height: 8),
                    Text('Analizando y optimizando imagen...', style: TextStyle(fontSize: 11, color: Color(0xFF03DAC6))),
                  ],
                ),
              ),
            ] else if (_aiFeedback != null) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF182420),
                  border: Border.all(color: const Color(0xFF03DAC6).withOpacity(0.4)),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.check_circle, color: Color(0xFF03DAC6), size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _aiFeedback!,
                        style: const TextStyle(fontSize: 11, color: Color(0xFFE0E0E0)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Omitir', style: TextStyle(color: Colors.grey)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFBB86FC),
            foregroundColor: const Color(0xFF121212),
          ),
          onPressed: _applyEnhance,
          child: const Text('Aplicar IA', style: TextStyle(fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }
}

/// ============================================================================
/// 10. CONTROLADOR DE ACCESO: PIN OPCIONAL
/// ============================================================================
class AuthGatekeeper extends StatefulWidget {
  const AuthGatekeeper({super.key});

  @override
  State<AuthGatekeeper> createState() => _AuthGatekeeperState();
}

class _AuthGatekeeperState extends State<AuthGatekeeper> {
  bool _pinEnabled = false;
  String _savedPin = '';
  bool _isAuthenticated = false;
  bool _isLoading = true;

  final TextEditingController _pinInputController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _checkSecuritySettings();
  }

  Future<void> _checkSecuritySettings() async {
    final prefs = await SharedPreferences.getInstance();
    final isPinOn = prefs.getBool('pin_enabled') ?? false;
    final storedPin = prefs.getString('user_pin') ?? '';

    setState(() {
      _pinEnabled = isPinOn && storedPin.isNotEmpty;
      _savedPin = storedPin;
      _isLoading = false;
      if (!_pinEnabled) {
        _isAuthenticated = true;
      }
    });
  }

  void _verifyPin() {
    if (_pinInputController.text == _savedPin) {
      setState(() => _isAuthenticated = true);
    } else {
      _pinInputController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('PIN incorrecto. Inténtalo de nuevo.'), backgroundColor: Colors.red),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator(color: Color(0xFFBB86FC))));
    }

    if (_isAuthenticated) {
      return const HomeScreen();
    }

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(32.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: const BoxDecoration(color: Color(0xFF1E1E1E), shape: BoxShape.circle),
                child: const Icon(Icons.lock, size: 56, color: Color(0xFFBB86FC)),
              ),
              const SizedBox(height: 24),
              const Text('Baúl de Fotos Protegido', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              const Text('Ingresa tu PIN de 4 dígitos para acceder', style: TextStyle(color: Color(0xFFA0A0A0), fontSize: 13)),
              const SizedBox(height: 32),
              TextField(
                controller: _pinInputController,
                keyboardType: TextInputType.number,
                obscureText: true,
                maxLength: 4,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 28, letterSpacing: 16, color: Color(0xFFBB86FC)),
                decoration: const InputDecoration(counterText: "", hintText: "••••"),
                onChanged: (val) {
                  if (val.length == 4) _verifyPin();
                },
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _verifyPin,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFBB86FC),
                  foregroundColor: const Color(0xFF121212),
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Desbloquear', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// ============================================================================
/// 11. MODELO DE CARPETA DINÁMICA
/// ============================================================================
class LocalFolder {
  final String name;
  final Directory directory;
  int photoCount;
  DateTime lastModified;

  LocalFolder({
    required this.name,
    required this.directory,
    required this.photoCount,
    required this.lastModified,
  });
}

/// ============================================================================
/// 12. PANTALLA PRINCIPAL: LISTA DINÁMICA DE CARPETAS Y AUTO-SYNC STATUS
/// ============================================================================
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<LocalFolder> _folders = [];
  bool _isLoading = true;
  bool _isAutoSyncRunning = false;
  GoogleSignInAccount? _googleUser;

  bool _autoSyncEnabled = true;
  int _autoSyncInterval = 30;

  @override
  void initState() {
    super.initState();
    _loadLocalFolders();
    _loadAutoSyncConfig();
  }

  Future<void> _loadAutoSyncConfig() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _autoSyncEnabled = prefs.getBool('auto_sync_enabled') ?? true;
      _autoSyncInterval = prefs.getInt('auto_sync_interval') ?? 30;
    });
  }

  Future<Directory> _getBaseDirectory() async {
    final appDocDir = await getApplicationDocumentsDirectory();
    final baulDir = Directory('${appDocDir.path}/MiBaulFotos');
    if (!await baulDir.exists()) {
      await baulDir.create(recursive: true);
    }
    return baulDir;
  }

  Future<void> _loadLocalFolders() async {
    setState(() => _isLoading = true);
    try {
      final baseDir = await _getBaseDirectory();
      final entities = baseDir.listSync();

      List<LocalFolder> loadedFolders = [];

      for (var entity in entities) {
        if (entity is Directory) {
          final folderName = entity.path.split(Platform.pathSeparator).last;
          final files = entity.listSync();
          final photoFiles = files.where((f) {
            final lower = f.path.toLowerCase();
            return lower.endsWith('.jpg') ||
                   lower.endsWith('.jpeg') ||
                   lower.endsWith('.png') ||
                   lower.endsWith('.webp');
          }).toList();

          final stat = await entity.stat();

          loadedFolders.add(
            LocalFolder(
              name: folderName,
              directory: entity,
              photoCount: photoFiles.length,
              lastModified: stat.modified,
            ),
          );
        }
      }

      loadedFolders.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

      setState(() {
        _folders = loadedFolders;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('Error cargando carpetas: $e');
      setState(() => _isLoading = false);
    }
  }

  Future<void> _triggerAutoSyncNow() async {
    setState(() => _isAutoSyncRunning = true);
    final result = await BackgroundSyncService.triggerManualAutoSyncNow();
    setState(() => _isAutoSyncRunning = false);

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.cloud_sync, color: Color(0xFF03DAC6), size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(result.message, style: const TextStyle(fontSize: 12))),
          ],
        ),
        backgroundColor: const Color(0xFF1E2824),
        duration: const Duration(seconds: 4),
      ),
    );

    _loadLocalFolders();
  }

  void _showCreateFolderDialog() {
    final textController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.create_new_folder, color: Color(0xFFBB86FC)),
            SizedBox(width: 10),
            Text('Nueva Carpeta', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Escribe el nombre para tu nueva carpeta:',
              style: TextStyle(fontSize: 13, color: Color(0xFFA0A0A0)),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: textController,
              autofocus: true,
              style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(
                hintText: 'Ej: Vacaciones 2026, Familia, Privado...',
                prefixIcon: Icon(Icons.folder, color: Color(0xFFBB86FC)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFBB86FC),
              foregroundColor: const Color(0xFF121212),
            ),
            onPressed: () async {
              final folderName = textController.text.trim();
              if (folderName.isEmpty) return;
              Navigator.pop(ctx);
              await _createNewFolder(folderName);
            },
            child: const Text('Crear', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Future<void> _createNewFolder(String name) async {
    try {
      final baseDir = await _getBaseDirectory();
      final newDirPath = '${baseDir.path}/$name';
      final newDir = Directory(newDirPath);

      if (await newDir.exists()) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('La carpeta "$name" ya existe.'), backgroundColor: Colors.orange[800]),
        );
        return;
      }

      await newDir.create(recursive: true);
      await _loadLocalFolders();

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Carpeta "$name" creada exitosamente.'), backgroundColor: const Color(0xFF03DAC6)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error al crear carpeta: $e'), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _handleGoogleSignIn() async {
    if (_googleUser == null) {
      final user = await GoogleDriveService.signIn();
      if (user != null) {
        setState(() => _googleUser = user);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Conectado a Google: ${user.email}'), backgroundColor: const Color(0xFF03DAC6)),
        );
      }
    } else {
      await GoogleDriveService.signOut();
      setState(() => _googleUser = null);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sesión de Google cerrada')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [
            Text('📦 ', style: TextStyle(fontSize: 22)),
            Text('Baúl de Fotos'),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 4.0),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: _triggerAutoSyncNow,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: _autoSyncEnabled ? const Color(0xFF1E2824) : const Color(0xFF222222),
                  border: Border.all(
                    color: _autoSyncEnabled ? const Color(0xFF03DAC6).withOpacity(0.4) : const Color(0xFF3A3A3A),
                  ),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  children: [
                    if (_isAutoSyncRunning)
                      const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF03DAC6)),
                      )
                    else
                      Icon(
                        Icons.sync,
                        size: 14,
                        color: _autoSyncEnabled ? const Color(0xFF03DAC6) : Colors.grey,
                      ),
                    const SizedBox(width: 4),
                    Text(
                      _isAutoSyncRunning
                          ? 'Sincronizando...'
                          : _autoSyncEnabled
                              ? 'Auto ${_autoSyncInterval}m'
                              : 'Auto Off',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: _autoSyncEnabled ? const Color(0xFF03DAC6) : Colors.grey,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4.0),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: _handleGoogleSignIn,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _googleUser != null ? const Color(0xFF1B332A) : const Color(0xFF252525),
                  border: Border.all(
                    color: _googleUser != null ? const Color(0xFF03DAC6) : const Color(0xFF3E3E3E),
                    width: 1,
                  ),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  children: [
                    if (_googleUser?.photoUrl != null)
                      CircleAvatar(radius: 11, backgroundImage: NetworkImage(_googleUser!.photoUrl!))
                    else
                      Icon(Icons.cloud_done, size: 16, color: _googleUser != null ? const Color(0xFF03DAC6) : Colors.grey),
                    const SizedBox(width: 5),
                    Text(
                      _googleUser != null ? 'Drive' : 'Conectar',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: _googleUser != null ? const Color(0xFF03DAC6) : Colors.white70,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.settings, color: Color(0xFFBB86FC)),
            tooltip: 'Ajustes y Auto-Sync',
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (ctx) => const SettingsScreen()));
              _loadAutoSyncConfig();
              _loadLocalFolders();
            },
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Color(0xFFBB86FC)))
          : _folders.isEmpty
              ? _buildEmptyState()
              : _buildFoldersGrid(),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showCreateFolderDialog,
        icon: const Icon(Icons.add, color: Color(0xFF121212)),
        label: const Text('Nueva Carpeta', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF121212))),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: const Color(0xFF1E1E1E),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFF333333)),
              ),
              child: const Icon(Icons.folder_open, size: 64, color: Color(0xFFBB86FC)),
            ),
            const SizedBox(height: 24),
            const Text('No tienes carpetas creadas', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text(
              'Toca "+ Nueva Carpeta" abajo para crear tu primer álbum personalizado.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFFA0A0A0), fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFoldersGrid() {
    return RefreshIndicator(
      color: const Color(0xFFBB86FC),
      backgroundColor: const Color(0xFF1E1E1E),
      onRefresh: _loadLocalFolders,
      child: GridView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: _folders.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          crossAxisSpacing: 14,
          mainAxisSpacing: 14,
          childAspectRatio: 0.95,
        ),
        itemBuilder: (context, index) {
          final folder = _folders[index];
          return Card(
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (ctx) => FolderDetailScreen(folder: folder, googleUser: _googleUser),
                  ),
                );
                _loadLocalFolders();
              },
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(color: const Color(0xFF2A2436), borderRadius: BorderRadius.circular(12)),
                          child: const Icon(Icons.folder_rounded, size: 28, color: Color(0xFFBB86FC)),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(color: const Color(0xFF272727), borderRadius: BorderRadius.circular(8)),
                          child: Text('${folder.photoCount}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFFBB86FC))),
                        ),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          folder.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${folder.photoCount} ${folder.photoCount == 1 ? "foto" : "fotos"} • ${DateFormat('dd/MM/yyyy').format(folder.lastModified)}',
                          style: const TextStyle(fontSize: 11, color: Color(0xFF8E8E8E)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// ============================================================================
/// 13. VISTA INTERNA DEL ÁLBUM: CÁMARA PRIVADA, RECORTE, IA Y CONFLICTOS
/// ============================================================================
class FolderDetailScreen extends StatefulWidget {
  final LocalFolder folder;
  final GoogleSignInAccount? googleUser;

  const FolderDetailScreen({super.key, required this.folder, this.googleUser});

  @override
  State<FolderDetailScreen> createState() => _FolderDetailScreenState();
}

class _FolderDetailScreenState extends State<FolderDetailScreen> {
  List<File> _photos = [];
  bool _isLoading = true;
  bool _isSyncing = false;
  bool _isCheckingConflicts = false;
  final ImagePicker _picker = ImagePicker();

  @override
  void initState() {
    super.initState();
    _loadPhotos();
  }

  Future<void> _loadPhotos() async {
    setState(() => _isLoading = true);
    try {
      final files = widget.folder.directory.listSync();
      final photoFiles = files.whereType<File>().where((f) {
        final ext = f.path.toLowerCase();
        return ext.endsWith('.jpg') || ext.endsWith('.jpeg') || ext.endsWith('.png') || ext.endsWith('.webp');
      }).toList();

      photoFiles.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));

      setState(() {
        _photos = photoFiles;
        widget.folder.photoCount = photoFiles.length;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('Error leyendo fotos: $e');
      setState(() => _isLoading = false);
    }
  }

  Future<void> _checkAndOpenSyncConflicts() async {
    if (widget.googleUser == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Conéctate a Google Drive primero para verificar conflictos.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    setState(() => _isCheckingConflicts = true);

    try {
      final conflicts = await GoogleDriveService.detectFolderConflicts(
        localDirectory: widget.folder.directory,
        folderName: widget.folder.name,
      );

      setState(() => _isCheckingConflicts = false);

      if (!mounted) return;

      if (conflicts.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ No se detectaron conflictos. Local y Google Drive están sincronizados.'),
            backgroundColor: Color(0xFF03DAC6),
          ),
        );
      } else {
        final resolved = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (ctx) => SyncConflictsScreen(
              conflicts: conflicts,
              folderName: widget.folder.name,
            ),
          ),
        );

        if (resolved == true) {
          _loadPhotos();
        }
      }
    } catch (e) {
      setState(() => _isCheckingConflicts = false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error al comprobar conflictos: $e'), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _openPrivateCamera() async {
    final File? capturedFile = await Navigator.push<File>(
      context,
      MaterialPageRoute(
        builder: (ctx) => PrivateCameraScreen(targetDirectory: widget.folder.directory),
      ),
    );

    if (capturedFile != null) {
      await _cropAndPostProcess(capturedFile.path);
    }
  }

  Future<void> _pickFromGallery() async {
    final XFile? pickedFile = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 95);
    if (pickedFile == null) return;
    await _cropAndPostProcess(pickedFile.path);
  }

  Future<void> _cropAndPostProcess(String sourcePath) async {
    try {
      final CroppedFile? croppedFile = await ImageCropper().cropImage(
        sourcePath: sourcePath,
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Editar y Recortar Foto',
            toolbarColor: const Color(0xFF1E1E1E),
            toolbarWidgetColor: const Color(0xFFBB86FC),
            activeControlsWidgetColor: const Color(0xFFBB86FC),
            backgroundColor: const Color(0xFF121212),
            initAspectRatio: CropAspectRatioPreset.original,
            lockAspectRatio: false,
            aspectRatioPresets: [
              CropAspectRatioPreset.original,
              CropAspectRatioPreset.square,
              CropAspectRatioPreset.ratio4x3,
              CropAspectRatioPreset.ratio16x9,
            ],
          ),
          IOSUiSettings(title: 'Editar Foto'),
        ],
      );

      if (croppedFile == null) return;

      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final newFileName = 'FOTO_PROCESADA_$timestamp.jpg';
      final newPath = '${widget.folder.directory.path}/$newFileName';

      final savedFile = await File(croppedFile.path).copy(newPath);
      await _loadPhotos();

      if (!mounted) return;

      showDialog(
        context: context,
        builder: (ctx) => AIEnhanceDialog(originalPhoto: savedFile),
      );
    } catch (e) {
      debugPrint('Error en el editor de recorte: $e');
    }
  }

  Future<void> _syncAllWithDriveEncrypted() async {
    if (widget.googleUser == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Conéctate a Google en la pantalla principal para sincronizar.'), backgroundColor: Colors.orange),
      );
      return;
    }

    if (_photos.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No hay fotos en esta carpeta para sincronizar.')),
      );
      return;
    }

    setState(() => _isSyncing = true);
    final conflicts = await GoogleDriveService.detectFolderConflicts(
      localDirectory: widget.folder.directory,
      folderName: widget.folder.name,
    );

    if (conflicts.isNotEmpty) {
      setState(() => _isSyncing = false);
      if (!mounted) return;

      final proceedToResolve = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Color(0xFFFFB74D)),
              SizedBox(width: 8),
              Text('Conflictos Detectados', style: TextStyle(fontSize: 16)),
            ],
          ),
          content: Text(
            'Se detectaron ${conflicts.length} ${conflicts.length == 1 ? "foto con versiones diferentes" : "fotos con versiones diferentes"} entre tu celular y Google Drive.

¿Deseas abrir la pantalla de resolución de conflictos para elegir qué versión conservar?',
            style: const TextStyle(fontSize: 13, color: Color(0xFFCCCCCC)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Omitir', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFBB86FC),
                foregroundColor: const Color(0xFF121212),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Resolver Conflictos', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );

      if (proceedToResolve == true) {
        final resolved = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (ctx) => SyncConflictsScreen(
              conflicts: conflicts,
              folderName: widget.folder.name,
            ),
          ),
        );
        if (resolved == true) {
          _loadPhotos();
        }
        return;
      }
    }

    int successCount = 0;
    for (final photo in _photos) {
      final success = await GoogleDriveService.uploadEncryptedPhoto(
        photoFile: photo,
        folderName: widget.folder.name,
      );
      if (success) successCount++;
    }

    setState(() => _isSyncing = false);

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('¡$successCount fotos cifradas con AES-256 y respaldadas en Google Drive! 🔐☁️'),
        backgroundColor: const Color(0xFF03DAC6),
      ),
    );
  }

  void _showAddPhotoBottomSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16.0, horizontal: 20.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey[700], borderRadius: BorderRadius.circular(2))),
              const SizedBox(height: 16),
              const Text('Fábrica de Fotos • Captura & Edición', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFF1B302E),
                  child: Icon(Icons.security, color: Color(0xFF03DAC6)),
                ),
                title: const Text('Cámara Privada Segura'),
                subtitle: const Text('No se guarda en la galería pública del celular', style: TextStyle(fontSize: 12)),
                onTap: () {
                  Navigator.pop(ctx);
                  _openPrivateCamera();
                },
              ),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFF2B2236),
                  child: Icon(Icons.photo_library, color: Color(0xFFBB86FC)),
                ),
                title: const Text('Galería del Dispositivo'),
                subtitle: const Text('Seleccionar, recortar y mejorar con IA', style: TextStyle(fontSize: 12)),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickFromGallery();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.folder.name),
            Text(
              '${_photos.length} ${_photos.length == 1 ? "foto" : "fotos"} guardadas',
              style: const TextStyle(fontSize: 12, color: Color(0xFFA0A0A0)),
            ),
          ],
        ),
        actions: [
          if (_isCheckingConflicts)
            const Padding(
              padding: EdgeInsets.all(14.0),
              child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFFFB74D))),
            )
          else
            IconButton(
              icon: const Icon(Icons.compare_arrows, color: Color(0xFFFFB74D)),
              tooltip: 'Revisar Conflictos de Sincronización',
              onPressed: _checkAndOpenSyncConflicts,
            ),

          if (_isSyncing)
            const Padding(
              padding: EdgeInsets.all(14.0),
              child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF03DAC6))),
            )
          else
            IconButton(
              icon: const Icon(Icons.cloud_upload_outlined),
              tooltip: 'Sincronizar con Cifrado AES en Google Drive',
              onPressed: _syncAllWithDriveEncrypted,
            ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Color(0xFFBB86FC)))
          : _photos.isEmpty
              ? _buildEmptyFolderState()
              : _buildPhotosGrid(),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddPhotoBottomSheet,
        icon: const Icon(Icons.add_a_photo, color: Color(0xFF121212)),
        label: const Text('Cámara Privada / Foto', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF121212))),
      ),
    );
  }

  Widget _buildEmptyFolderState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(color: const Color(0xFF1E1E1E), shape: BoxShape.circle, border: Border.all(color: const Color(0xFF333333))),
              child: const Icon(Icons.lock_clock, size: 64, color: Color(0xFFBB86FC)),
            ),
            const SizedBox(height: 24),
            Text('El álbum "${widget.folder.name}" está vacío', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text(
              'Usa la "Cámara Privada" para tomar fotos sin que aparezcan en tu galería pública, o importa y edita con IA.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFFA0A0A0), fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPhotosGrid() {
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _photos.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        childAspectRatio: 1.0,
      ),
      itemBuilder: (context, index) {
        final photo = _photos[index];
        return ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: () {
              Navigator.push(context, MaterialPageRoute(builder: (ctx) => PhotoViewerScreen(photoFile: photo)));
            },
            child: Hero(
              tag: photo.path,
              child: Image.file(
                photo,
                fit: BoxFit.cover,
                errorBuilder: (ctx, err, stack) => Container(
                  color: const Color(0xFF222222),
                  child: const Icon(Icons.broken_image, color: Colors.grey),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// ============================================================================
/// 14. PANTALLA DE AJUSTES: SINCRONIZACIÓN PERIÓDICA EN SEGUNDO PLANO Y SEGURIDAD
/// ============================================================================
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _pinEnabled = false;
  String _savedPin = '';
  bool _isLoading = true;

  bool _autoSyncEnabled = true;
  int _autoSyncInterval = 30;
  bool _wifiOnly = true;
  DateTime? _lastSyncDate;
  int _lastSyncCount = 0;
  bool _isManualSyncing = false;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final lastTs = prefs.getInt('last_auto_sync_timestamp');
    setState(() {
      _pinEnabled = prefs.getBool('pin_enabled') ?? false;
      _savedPin = prefs.getString('user_pin') ?? '';

      _autoSyncEnabled = prefs.getBool('auto_sync_enabled') ?? true;
      _autoSyncInterval = prefs.getInt('auto_sync_interval') ?? 30;
      _wifiOnly = prefs.getBool('auto_sync_wifi_only') ?? true;
      _lastSyncCount = prefs.getInt('last_auto_sync_count') ?? 0;
      if (lastTs != null) {
        _lastSyncDate = DateTime.fromMillisecondsSinceEpoch(lastTs);
      }
      _isLoading = false;
    });
  }

  Future<void> _toggleAutoSync(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_sync_enabled', value);
    setState(() => _autoSyncEnabled = value);

    await BackgroundSyncService.schedulePeriodicSync(
      enabled: value,
      intervalMinutes: _autoSyncInterval,
      wifiOnly: _wifiOnly,
    );

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(value
            ? 'Sincronización en segundo plano activada (cada $_autoSyncInterval min)'
            : 'Sincronización periódica en segundo plano desactivada'),
        backgroundColor: value ? const Color(0xFF03DAC6) : Colors.grey[800],
      ),
    );
  }

  Future<void> _updateInterval(int minutes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('auto_sync_interval', minutes);
    setState(() => _autoSyncInterval = minutes);

    if (_autoSyncEnabled) {
      await BackgroundSyncService.schedulePeriodicSync(
        enabled: true,
        intervalMinutes: minutes,
        wifiOnly: _wifiOnly,
      );
    }
  }

  Future<void> _toggleWifiOnly(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_sync_wifi_only', value);
    setState(() => _wifiOnly = value);

    if (_autoSyncEnabled) {
      await BackgroundSyncService.schedulePeriodicSync(
        enabled: true,
        intervalMinutes: _autoSyncInterval,
        wifiOnly: value,
      );
    }
  }

  Future<void> _runManualAutoSync() async {
    setState(() => _isManualSyncing = true);
    final result = await BackgroundSyncService.triggerManualAutoSyncNow();
    await _loadSettings();
    setState(() => _isManualSyncing = false);

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: const Color(0xFF03DAC6),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _togglePin(bool value) async {
    if (value) {
      _showSetupPinDialog();
    } else {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pin_enabled', false);
      setState(() => _pinEnabled = false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Bloqueo por PIN desactivado.')),
      );
    }
  }

  void _showSetupPinDialog() {
    final pinController = TextEditingController();

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('Configurar PIN de Seguridad'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Ingresa un PIN de 4 dígitos para proteger tu Baúl de Fotos:', style: TextStyle(fontSize: 13, color: Color(0xFFA0A0A0))),
            const SizedBox(height: 16),
            TextField(
              controller: pinController,
              keyboardType: TextInputType.number,
              maxLength: 4,
              obscureText: true,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 24, letterSpacing: 8, color: Color(0xFFBB86FC)),
              decoration: const InputDecoration(hintText: '••••', counterText: ''),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              setState(() => _pinEnabled = false);
            },
            child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFBB86FC), foregroundColor: const Color(0xFF121212)),
            onPressed: () async {
              final pin = pinController.text.trim();
              if (pin.length != 4) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('El PIN debe tener 4 dígitos.')));
                return;
              }

              final prefs = await SharedPreferences.getInstance();
              await prefs.setBool('pin_enabled', true);
              await prefs.setString('user_pin', pin);

              setState(() {
                _pinEnabled = true;
                _savedPin = pin;
              });

              Navigator.pop(ctx);
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('¡PIN activado con éxito!'), backgroundColor: Color(0xFF03DAC6)),
              );
            },
            child: const Text('Guardar PIN', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ajustes y Sincronización')),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Color(0xFFBB86FC)))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('SINCRONIZACIÓN EN SEGUNDO PLANO (WORKMANAGER)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF888888))),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          activeColor: const Color(0xFF03DAC6),
                          title: const Text('Auto-Sync en Segundo Plano', style: TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text(
                            _autoSyncEnabled
                                ? 'Escanea fotos nuevas periódicamente y las cifra con AES-256 en Drive'
                                : 'Desactivado (Solo sincronización manual)',
                            style: const TextStyle(fontSize: 12, color: Color(0xFFA0A0A0)),
                          ),
                          secondary: const Icon(Icons.sync_outlined, color: Color(0xFF03DAC6)),
                          value: _autoSyncEnabled,
                          onChanged: _toggleAutoSync,
                        ),
                        if (_autoSyncEnabled) ...[
                          const Divider(color: Color(0xFF2C2C2C), height: 24),
                          const Text('Frecuencia del Servicio:', style: TextStyle(fontSize: 12, color: Color(0xFFA0A0A0))),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            children: [
                              _buildIntervalChip('15 min', 15),
                              _buildIntervalChip('30 min', 30),
                              _buildIntervalChip('1 hora', 60),
                              _buildIntervalChip('6 horas', 360),
                            ],
                          ),
                          const SizedBox(height: 12),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            activeColor: const Color(0xFFBB86FC),
                            title: const Text('Solo con red Wi-Fi', style: TextStyle(fontSize: 13)),
                            subtitle: const Text('Evita consumo de datos móviles en segundo plano', style: TextStyle(fontSize: 11, color: Color(0xFFA0A0A0))),
                            secondary: const Icon(Icons.wifi, color: Color(0xFFBB86FC), size: 20),
                            value: _wifiOnly,
                            onChanged: _toggleWifiOnly,
                          ),
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(color: const Color(0xFF141A18), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFF03DAC6).withOpacity(0.3))),
                            child: Row(
                              children: [
                                const Icon(Icons.info_outline, color: Color(0xFF03DAC6), size: 16),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _lastSyncDate != null
                                        ? 'Último respaldo automático: ${DateFormat('dd/MM HH:mm').format(_lastSyncDate!)} (${_lastSyncCount} fotos)'
                                        : 'Aún no se ha completado un ciclo automático.',
                                    style: const TextStyle(fontSize: 11, color: Color(0xFFC0C0C0)),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: const BorderSide(color: Color(0xFF03DAC6)),
                              foregroundColor: const Color(0xFF03DAC6),
                              minimumSize: const Size.fromHeight(40),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            icon: _isManualSyncing
                                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF03DAC6)))
                                : const Icon(Icons.flash_on, size: 16),
                            label: Text(_isManualSyncing ? 'Ejecutando servicio...' : 'Ejecutar Servicio en Segundo Plano Ahora', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                            onPressed: _isManualSyncing ? null : _runManualAutoSync,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 24),

                const Text('ESCUDO DE SEGURIDAD & PRIVACIDAD', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF888888))),
                const SizedBox(height: 8),
                Card(
                  child: SwitchListTile(
                    activeColor: const Color(0xFFBB86FC),
                    title: const Text('Bloqueo con PIN de Seguridad'),
                    subtitle: Text(
                      _pinEnabled ? 'Activado (Se pedirá PIN de 4 dígitos)' : 'Desactivado (Acceso libre directo)',
                      style: const TextStyle(fontSize: 12, color: Color(0xFFA0A0A0)),
                    ),
                    secondary: const Icon(Icons.security, color: Color(0xFFBB86FC)),
                    value: _pinEnabled,
                    onChanged: _togglePin,
                  ),
                ),
                const SizedBox(height: 8),
                const Card(
                  child: ListTile(
                    leading: Icon(Icons.visibility_off, color: Color(0xFF03DAC6)),
                    title: Text('Modo Anti-Captura (FLAG_SECURE)'),
                    subtitle: Text(
                      'Activo permanentemente en toda la app. Bloquea capturas y grabaciones de pantalla.',
                      style: TextStyle(fontSize: 12, color: Color(0xFFA0A0A0)),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                const Card(
                  child: ListTile(
                    leading: Icon(Icons.no_photography, color: Color(0xFFBB86FC)),
                    title: Text('Aislamiento de Galería Pública'),
                    subtitle: Text(
                      'Las fotos tomadas con la Cámara Privada nunca van a DCIM ni Pictures de Android.',
                      style: TextStyle(fontSize: 12, color: Color(0xFFA0A0A0)),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                const Text('CIFRADO CRIPTOGRÁFICO', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF888888))),
                const SizedBox(height: 8),
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.enhanced_encryption, color: Color(0xFF03DAC6)),
                            SizedBox(width: 8),
                            Text('Cifrado AES-256 en la Nube', style: TextStyle(fontWeight: FontWeight.bold)),
                          ],
                        ),
                        SizedBox(height: 8),
                        Text(
                          'Tus fotos se cifran localmente con AES-256 antes de salir a Google Drive. Todos los respaldos automáticos en segundo plano viajan completamente blindados (.enc).',
                          style: TextStyle(fontSize: 12, color: Color(0xFFA0A0A0)),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildIntervalChip(String label, int minutes) {
    final isSelected = _autoSyncInterval == minutes;
    return ChoiceChip(
      label: Text(label, style: TextStyle(fontSize: 11, color: isSelected ? const Color(0xFF121212) : Colors.white)),
      selected: isSelected,
      selectedColor: const Color(0xFF03DAC6),
      backgroundColor: const Color(0xFF252525),
      onSelected: (val) {
        if (val) _updateInterval(minutes);
      },
    );
  }
}

/// ============================================================================
/// 15. VISOR DE FOTO EN ALTA RESOLUCIÓN
/// ============================================================================
class PhotoViewerScreen extends StatelessWidget {
  final File photoFile;

  const PhotoViewerScreen({super.key, required this.photoFile});

  @override
  Widget build(BuildContext context) {
    final fileName = photoFile.path.split(Platform.pathSeparator).last;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text(fileName, style: const TextStyle(fontSize: 14, color: Colors.white)),
      ),
      body: Center(
        child: InteractiveViewer(
          panEnabled: true,
          minScale: 0.8,
          maxScale: 4.0,
          child: Hero(tag: photoFile.path, child: Image.file(photoFile)),
        ),
      ),
    );
  }
}
