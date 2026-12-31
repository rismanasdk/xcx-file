import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:xcx/src/rust/api/converter.dart';

class ConverterScreen extends StatefulWidget {
  const ConverterScreen({super.key});

  @override
  State<ConverterScreen> createState() => _ConverterScreenState();
}

class _ConverterScreenState extends State<ConverterScreen> {
  static const List<String> _allowedExtensions = [
    'png',
    'jpg',
    'jpeg',
    'webp',
    'csv',
    'json',
    'zip',
    'tar.gz',
    'gz',
    'tgz',
  ];

  String? _inputPath;
  String? _inputFileName;
  int? _inputFileSize;

  List<String> _targets = const [];
  String? _selectedTarget;
  int _pickGeneration = 0;

  String? _convertedOutputPath;
  String? _convertedFileName;
  String? _convertedFormat;
  int? _convertedFileSize;

  String? _savedMessage;
  String? _errorMessage;

  String? _loadingLabel;
  bool get _isBusy => _loadingLabel != null;

  @override
  void dispose() {
    final pathToClean = _convertedOutputPath;
    if (pathToClean != null) {
      unawaited(_deleteFileIfExists(pathToClean));
    }
    super.dispose();
  }

  Future<void> _pickFile() async {
    if (_isBusy) return;

    setState(() {
      _errorMessage = null;
      _savedMessage = null;
      _loadingLabel = 'Membuka pemilih file...';
    });

    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: _allowedExtensions,
      );

      if (!mounted) return;

      if (file == null) {
        setState(() => _loadingLabel = null);
        return;
      }

      final inputPath = file.path;
      if (inputPath == null || inputPath.isEmpty) {
        setState(() {
          _loadingLabel = null;
          _errorMessage =
              'Lokasi file tidak dapat diakses. Coba pilih file PNG, JPG, WebP, CSV, JSON, ZIP, TAR.GZ, atau TGZ lain.';
        });
        return;
      }

      setState(() => _loadingLabel = 'Memeriksa format tujuan...');

      final previousOutput = _convertedOutputPath;
      if (previousOutput != null) {
        unawaited(_deleteFileIfExists(previousOutput));
      }

      final fileSize = file.lengthSync() ?? await file.length();
      final targets = await supportedTargets(inputPath: inputPath);

      if (!mounted) return;

      if (targets.isEmpty) {
        setState(() {
          _pickGeneration++;
          _inputPath = inputPath;
          _inputFileName = file.name;
          _inputFileSize = fileSize;
          _targets = const [];
          _selectedTarget = null;
          _convertedOutputPath = null;
          _convertedFileName = null;
          _convertedFormat = null;
          _convertedFileSize = null;
          _loadingLabel = null;
          _errorMessage =
              'File tidak dapat dibaca atau format tidak didukung. Pilih file PNG, JPG, WebP, CSV, JSON, ZIP, TAR.GZ, atau TGZ yang valid.';
        });
        return;
      }

      setState(() {
        _pickGeneration++;
        _inputPath = inputPath;
        _inputFileName = file.name;
        _inputFileSize = fileSize;
        _targets = targets;
        _selectedTarget = null;
        _convertedOutputPath = null;
        _convertedFileName = null;
        _convertedFormat = null;
        _convertedFileSize = null;
        _loadingLabel = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingLabel = null;
        _errorMessage = 'Gagal memilih file: ${_formatError(error)}';
      });
    }
  }

  Future<void> _convertFile() async {
    final inputPath = _inputPath;
    final inputFileName = _inputFileName;
    final target = _selectedTarget;

    if (_isBusy || inputPath == null || inputFileName == null || target == null) {
      return;
    }

    setState(() {
      _errorMessage = null;
      _savedMessage = null;
      _loadingLabel = 'Mengonversi file ke ${target.toUpperCase()}...';
    });

    final previousOutput = _convertedOutputPath;

    try {
      final tempDir = await getTemporaryDirectory();
      final outputDir = Directory(p.join(tempDir.path, 'xcx_converted'));
      await outputDir.create(recursive: true);

      final cleanExt = target.toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
      final baseName = _baseNameWithoutExtension(inputFileName);
      final safeBaseName = baseName.isEmpty ? 'converted' : baseName;
      final timestamp = DateTime.now().microsecondsSinceEpoch;
      final outputPath = p.join(
        outputDir.path,
        '${safeBaseName}_$timestamp.$cleanExt',
      );

      await convert(inputPath: inputPath, outputPath: outputPath);

      final outputFile = File(outputPath);
      if (!await outputFile.exists()) {
        throw StateError('File hasil konversi tidak ditemukan.');
      }

      final outputSize = await outputFile.length();

      if (previousOutput != null && previousOutput != outputPath) {
        unawaited(_deleteFileIfExists(previousOutput));
      }

      if (!mounted) {
        unawaited(_deleteFileIfExists(outputPath));
        return;
      }

      setState(() {
        _convertedOutputPath = outputPath;
        _convertedFileName = '$safeBaseName.$cleanExt';
        _convertedFormat = cleanExt;
        _convertedFileSize = outputSize;
        _loadingLabel = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingLabel = null;
        _errorMessage = 'Konversi gagal: ${_formatError(error)}';
      });
    }
  }

  Future<void> _saveConvertedFile() async {
    final outputPath = _convertedOutputPath;
    final outputFileName = _convertedFileName;
    final outputFormat = _convertedFormat;

    if (_isBusy ||
        outputPath == null ||
        outputFileName == null ||
        outputFormat == null) {
      return;
    }

    setState(() {
      _errorMessage = null;
      _savedMessage = null;
      _loadingLabel = 'Menyimpan file...';
    });

    try {
      final file = File(outputPath);
      if (!await file.exists()) {
        throw StateError(
          'File sementara hasil konversi sudah tidak tersedia. Silakan konversi ulang.',
        );
      }

      final mimeType = _mimeTypeForFormat(outputFormat);
      final Uri? savedUri;

      if (FilePicker.supportsSaveFileFromStream) {
        final stream = file.openRead().map(Uint8List.fromList);
        savedUri = await FilePicker.saveFileFromStream(
          dialogTitle: 'Simpan hasil konversi',
          fileName: outputFileName,
          mimeType: mimeType,
          data: stream,
        );
      } else {
        final bytes = await file.readAsBytes();
        savedUri = await FilePicker.saveFile(
          dialogTitle: 'Simpan hasil konversi',
          fileName: outputFileName,
          mimeType: mimeType,
          bytes: bytes,
        );
      }

      if (!mounted) return;

      if (savedUri == null) {
        setState(() => _loadingLabel = null);
        return;
      }

      final message = 'File "$outputFileName" berhasil disimpan.';
      setState(() {
        _loadingLabel = null;
        _savedMessage = message;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingLabel = null;
        _errorMessage = 'Gagal menyimpan file: ${_formatError(error)}';
      });
    }
  }

  void _onTargetChanged(String? value) {
    if (value == null || value == _selectedTarget) return;

    final previousOutput = _convertedOutputPath;
    if (previousOutput != null) {
      unawaited(_deleteFileIfExists(previousOutput));
    }

    setState(() {
      _selectedTarget = value;
      _convertedOutputPath = null;
      _convertedFileName = null;
      _convertedFormat = null;
      _convertedFileSize = null;
      _savedMessage = null;
      _errorMessage = null;
    });
  }

  Future<void> _deleteFileIfExists(String filePath) async {
    try {
      final file = File(filePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort cleanup of temporary files.
    }
  }

  String _baseNameWithoutExtension(String fileName) {
    final name = p.basename(fileName);
    if (name.toLowerCase().endsWith('.tar.gz')) {
      return name.substring(0, name.length - '.tar.gz'.length);
    }
    return p.basenameWithoutExtension(name);
  }

  String _mimeTypeForFormat(String format) {
    return switch (format.toLowerCase()) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'webp' => 'image/webp',
      'csv' => 'text/csv',
      'json' => 'application/json',
      'zip' => 'application/zip',
      'tar.gz' || 'tgz' => 'application/gzip',
      _ => 'application/octet-stream',
    };
  }

  String _formatBytes(int? bytes) {
    if (bytes == null) return '-';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  String _formatError(Object error) {
    final raw = error.toString().trim();
    if (raw.isEmpty) return 'Terjadi kesalahan yang tidak diketahui.';
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final canConvert =
        !_isBusy && _inputPath != null && _selectedTarget != null;
    final canSave = !_isBusy && _convertedOutputPath != null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('XCX Converter'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Konversi file PNG, JPG, WebP, CSV, JSON, ZIP, TAR.GZ, dan TGZ secara lokal di perangkat Anda.',
                style: textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),

              // Langkah 1: Pilih file
              OutlinedButton.icon(
                onPressed: _isBusy ? null : _pickFile,
                icon: const Icon(Icons.upload_file_outlined),
                label: Text(_inputPath == null ? 'Pilih File' : 'Ganti File'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),

              if (_inputPath != null) ...[
                const SizedBox(height: 16),
                _FilePreviewCard(
                  filePath: _inputPath!,
                  fileName: _inputFileName ?? p.basename(_inputPath!),
                  fileSizeLabel: _formatBytes(_inputFileSize),
                ),
              ],

              const SizedBox(height: 20),

              // Langkah 2: Format tujuan
              DropdownButtonFormField<String>(
                key: ValueKey('target-dropdown-$_pickGeneration'),
                initialValue: _targets.contains(_selectedTarget)
                    ? _selectedTarget
                    : null,
                decoration: const InputDecoration(
                  labelText: 'Format tujuan',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.transform_outlined),
                ),
                hint: Text(
                  _inputPath == null
                      ? 'Pilih file terlebih dahulu'
                      : _targets.isEmpty
                      ? 'Tidak ada format tersedia'
                      : 'Pilih format tujuan',
                ),
                items: _targets
                    .map(
                      (format) => DropdownMenuItem<String>(
                        value: format,
                        child: Text(format.toUpperCase()),
                      ),
                    )
                    .toList(),
                onChanged: (_isBusy || _targets.isEmpty) ? null : _onTargetChanged,
              ),

              if (_loadingLabel != null) ...[
                const SizedBox(height: 20),
                Card(
                  elevation: 0,
                  color: colorScheme.surfaceContainerHighest,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2.5),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                _loadingLabel!,
                                style: textTheme.bodyMedium,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        const LinearProgressIndicator(),
                      ],
                    ),
                  ),
                ),
              ],

              if (_errorMessage != null) ...[
                const SizedBox(height: 20),
                _StatusBanner(
                  icon: Icons.error_outline,
                  title: 'Terjadi kesalahan',
                  message: _errorMessage!,
                  backgroundColor: colorScheme.errorContainer,
                  foregroundColor: colorScheme.onErrorContainer,
                ),
              ],

              if (_convertedOutputPath != null) ...[
                const SizedBox(height: 20),
                Card(
                  elevation: 0,
                  color: colorScheme.primaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.check_circle_outline,
                              color: colorScheme.onPrimaryContainer,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Konversi selesai',
                                style: textTheme.titleSmall?.copyWith(
                                  color: colorScheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${_convertedFileName ?? ''} (${_formatBytes(_convertedFileSize)})',
                          style: textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onPrimaryContainer,
                          ),
                        ),
                        if (_savedMessage != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _savedMessage!,
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onPrimaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        FilledButton.icon(
                          onPressed: canSave ? _saveConvertedFile : null,
                          icon: const Icon(Icons.save_alt_outlined),
                          label: const Text('Simpan'),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          color: colorScheme.surface,
          border: Border(
            top: BorderSide(color: colorScheme.outlineVariant),
          ),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: canConvert ? _convertFile : null,
                icon: const Icon(Icons.sync_outlined),
                label: const Text('Convert'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FilePreviewCard extends StatelessWidget {
  const _FilePreviewCard({
    required this.filePath,
    required this.fileName,
    required this.fileSizeLabel,
  });

  final String filePath;
  final String fileName;
  final String fileSizeLabel;

  Widget _buildPreview(ColorScheme colorScheme) {
    final lowerName = fileName.toLowerCase();
    final ext = p.extension(lowerName);
    if (lowerName.endsWith('.tar.gz') || ext == '.tgz' || ext == '.zip') {
      return Icon(
        Icons.folder_zip_outlined,
        size: 32,
        color: colorScheme.primary,
      );
    }
    if (ext == '.csv') {
      return Icon(
        Icons.table_chart_outlined,
        size: 32,
        color: colorScheme.primary,
      );
    }
    if (ext == '.json') {
      return Icon(
        Icons.data_object_outlined,
        size: 32,
        color: colorScheme.primary,
      );
    }
    return Image.file(
      File(filePath),
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => Icon(
        Icons.image_outlined,
        color: colorScheme.onSurfaceVariant,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                width: 64,
                height: 64,
                color: colorScheme.surfaceContainerHighest,
                child: _buildPreview(colorScheme),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    fileName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    fileSizeLabel,
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.icon,
    required this.title,
    required this.message,
    required this.backgroundColor,
    required this.foregroundColor,
  });

  final IconData icon;
  final String title;
  final String message;
  final Color backgroundColor;
  final Color foregroundColor;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Card(
      elevation: 0,
      color: backgroundColor,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: foregroundColor),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: textTheme.titleSmall?.copyWith(
                      color: foregroundColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    message,
                    style: textTheme.bodyMedium?.copyWith(
                      color: foregroundColor,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
