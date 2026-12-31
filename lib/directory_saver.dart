import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Handles picking a destination folder and streaming files into it
/// without loading full file contents into memory.
abstract final class DirectorySaver {
  static const MethodChannel _channel = MethodChannel('com.rismanasdk.xcx/saf');

  /// Opens a folder picker and returns a platform directory handle
  /// (`content://` tree URI string on Android, or directory path on desktop),
  /// or `null` if the user cancels.
  static Future<String?> pickDirectory() async {
    if (Platform.isAndroid) {
      return _channel.invokeMethod<String>('pickDirectory');
    }

    final uri = await FilePicker.pickDirectory(
      dialogTitle: 'Pilih folder tujuan penyimpanan',
    );
    if (uri == null) return null;
    return uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
  }

  /// Copies [sourcePath] into [directoryHandle] using streaming I/O, choosing
  /// a collision-free name based on [fileName]. Returns the actual saved name.
  static Future<String> copyFileToDirectory({
    required String directoryHandle,
    required String sourcePath,
    required String fileName,
    required String mimeType,
  }) async {
    if (Platform.isAndroid) {
      final savedName = await _channel.invokeMethod<String>(
        'copyFileToDirectory',
        {
          'treeUri': directoryHandle,
          'sourcePath': sourcePath,
          'fileName': fileName,
          'mimeType': mimeType,
        },
      );
      if (savedName == null || savedName.isEmpty) {
        throw StateError('Gagal menyimpan file "$fileName".');
      }
      return savedName;
    }

    final sourceFile = File(sourcePath);
    if (!await sourceFile.exists()) {
      throw StateError('File sementara "$fileName" tidak ditemukan.');
    }

    final targetDir = Directory(directoryHandle);
    await targetDir.create(recursive: true);

    final uniqueName = await _pickUniqueLocalName(targetDir.path, fileName);
    final destinationFile = File(p.join(targetDir.path, uniqueName));

    final sink = destinationFile.openWrite();
    try {
      await sourceFile.openRead().pipe(sink);
    } catch (_) {
      await sink.close();
      if (await destinationFile.exists()) {
        await destinationFile.delete();
      }
      rethrow;
    }

    return uniqueName;
  }

  static Future<String> _pickUniqueLocalName(
    String directoryPath,
    String desiredName,
  ) async {
    if (!await File(p.join(directoryPath, desiredName)).exists()) {
      return desiredName;
    }

    final (stem, ext) = splitFileName(desiredName);
    var counter = 1;
    while (true) {
      final candidate = '$stem ($counter)$ext';
      if (!await File(p.join(directoryPath, candidate)).exists()) {
        return candidate;
      }
      counter++;
    }
  }

  /// Splits [fileName] into `(stem, extensionWithDot)` while treating
  /// `.tar.gz` as a single compound extension.
  static (String stem, String extension) splitFileName(String fileName) {
    final base = p.basename(fileName);
    if (base.toLowerCase().endsWith('.tar.gz')) {
      final stem = base.substring(0, base.length - '.tar.gz'.length);
      return (stem.isEmpty ? 'converted' : stem, '.tar.gz');
    }
    final dotIndex = base.lastIndexOf('.');
    if (dotIndex <= 0) {
      return (base.isEmpty ? 'converted' : base, '');
    }
    return (base.substring(0, dotIndex), base.substring(dotIndex));
  }
}
