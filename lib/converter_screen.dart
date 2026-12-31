import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:xcx/directory_saver.dart';
import 'package:xcx/src/rust/api/converter.dart';

enum _ConversionStatus { waiting, processing, done, failed }

class _BatchItem {
  _BatchItem({
    required this.id,
    required this.inputPath,
    required this.fileName,
    required this.fileSize,
    required this.targets,
    this.status = _ConversionStatus.waiting,
    this.errorMessage,
  });

  final int id;
  final String inputPath;
  final String fileName;
  final int? fileSize;
  final List<String> targets;

  String? selectedTarget;
  _ConversionStatus status;
  String? errorMessage;

  String? convertedOutputPath;
  String? convertedFileName;
  String? convertedFormat;
  int? convertedFileSize;

  String? savedFileName;
  String? saveError;
}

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

  final List<_BatchItem> _items = [];
  int _nextItemId = 0;

  bool _isBusy = false;
  String? _progressTitle;
  int _progressCompleted = 0;
  int _progressTotal = 0;
  String? _progressSummary;
  String? _globalError;

  @override
  void dispose() {
    for (final item in _items) {
      final pathToClean = item.convertedOutputPath;
      if (pathToClean != null) {
        unawaited(_deleteFileIfExists(pathToClean));
      }
    }
    super.dispose();
  }

  List<_BatchItem> get _convertibleItems => _items
      .where(
        (item) =>
            item.targets.isNotEmpty &&
            item.selectedTarget != null &&
            item.status != _ConversionStatus.done,
      )
      .toList();

  List<_BatchItem> get _doneItems => _items
      .where(
        (item) =>
            item.status == _ConversionStatus.done &&
            item.convertedOutputPath != null &&
            item.convertedFileName != null &&
            item.convertedFormat != null,
      )
      .toList();

  List<_BatchItem> get _unsavedDoneItems =>
      _doneItems.where((item) => item.savedFileName == null).toList();

  Future<void> _pickFiles() async {
    if (_isBusy) return;

    setState(() {
      _globalError = null;
      _isBusy = true;
      _progressTitle = 'Membuka pemilih file...';
      _progressCompleted = 0;
      _progressTotal = 0;
      _progressSummary = null;
    });

    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: _allowedExtensions,
      );

      if (!mounted) return;

      if (files.isEmpty) {
        setState(() {
          _isBusy = false;
          _progressTitle = null;
        });
        return;
      }

      setState(() {
        _progressTitle = 'Memeriksa format yang didukung...';
        _progressCompleted = 0;
        _progressTotal = files.length;
      });

      final newItems = <_BatchItem>[];

      for (final file in files) {
        final inputPath = file.path;
        final fileSize = file.lengthSync() ?? await file.length();

        if (inputPath == null || inputPath.isEmpty) {
          newItems.add(
            _BatchItem(
              id: _nextItemId++,
              inputPath: '',
              fileName: file.name,
              fileSize: fileSize,
              targets: const [],
              status: _ConversionStatus.failed,
              errorMessage: 'Lokasi file tidak dapat diakses.',
            ),
          );
        } else {
          try {
            final targets = await supportedTargets(inputPath: inputPath);
            if (targets.isEmpty) {
              newItems.add(
                _BatchItem(
                  id: _nextItemId++,
                  inputPath: inputPath,
                  fileName: file.name,
                  fileSize: fileSize,
                  targets: const [],
                  status: _ConversionStatus.failed,
                  errorMessage:
                      'File tidak dapat dibaca atau format tidak didukung.',
                ),
              );
            } else {
              newItems.add(
                _BatchItem(
                  id: _nextItemId++,
                  inputPath: inputPath,
                  fileName: file.name,
                  fileSize: fileSize,
                  targets: targets,
                ),
              );
            }
          } catch (error) {
            newItems.add(
              _BatchItem(
                id: _nextItemId++,
                inputPath: inputPath,
                fileName: file.name,
                fileSize: fileSize,
                targets: const [],
                status: _ConversionStatus.failed,
                errorMessage: _formatError(error),
              ),
            );
          }
        }

        if (!mounted) return;
        setState(() {
          _progressCompleted++;
        });
      }

      setState(() {
        _items.addAll(newItems);
        _isBusy = false;
        _progressTitle = null;
        _progressCompleted = 0;
        _progressTotal = 0;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        _progressTitle = null;
        _progressCompleted = 0;
        _progressTotal = 0;
        _globalError = 'Gagal memilih file: ${_formatError(error)}';
      });
    }
  }

  Future<void> _convertQueue() async {
    final queue = _convertibleItems;
    if (_isBusy || queue.isEmpty) return;

    final queueIds = queue.map((item) => item.id).toSet();
    final usedNames = <String>{
      for (final item in _items)
        if (!queueIds.contains(item.id) && item.convertedFileName != null)
          item.convertedFileName!.toLowerCase(),
    };

    setState(() {
      _globalError = null;
      _isBusy = true;
      _progressTitle = 'Mengonversi file...';
      _progressCompleted = 0;
      _progressTotal = queue.length;
      _progressSummary = null;
    });

    Directory outputDir;
    try {
      final tempDir = await getTemporaryDirectory();
      outputDir = Directory(p.join(tempDir.path, 'xcx_converted'));
      await outputDir.create(recursive: true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        _progressTitle = null;
        _progressTotal = 0;
        _globalError =
            'Gagal menyiapkan folder sementara: ${_formatError(error)}';
      });
      return;
    }

    var successCount = 0;
    var failureCount = 0;

    for (final item in queue) {
      if (!mounted) return;

      final target = item.selectedTarget;
      if (target == null) continue;

      final previousOutput = item.convertedOutputPath;

      setState(() {
        item.status = _ConversionStatus.processing;
        item.errorMessage = null;
        item.saveError = null;
        item.savedFileName = null;
      });

      try {
        final cleanExt = target.toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
        final baseName = _baseNameWithoutExtension(item.fileName);
        final safeBaseName = baseName.isEmpty ? 'converted' : baseName;
        final desiredName = '$safeBaseName.$cleanExt';
        final uniqueDisplayName = _reserveUniqueName(desiredName, usedNames);

        final timestamp = DateTime.now().microsecondsSinceEpoch;
        final outputPath = p.join(
          outputDir.path,
          '${item.id}_${timestamp}_$uniqueDisplayName',
        );

        await convert(inputPath: item.inputPath, outputPath: outputPath);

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

        successCount++;
        setState(() {
          item.convertedOutputPath = outputPath;
          item.convertedFileName = uniqueDisplayName;
          item.convertedFormat = cleanExt;
          item.convertedFileSize = outputSize;
          item.status = _ConversionStatus.done;
          item.errorMessage = null;
          _progressCompleted++;
        });
      } catch (error) {
        if (!mounted) return;
        failureCount++;
        setState(() {
          item.status = _ConversionStatus.failed;
          item.errorMessage = _formatError(error);
          _progressCompleted++;
        });
      }
    }

    if (!mounted) return;

    setState(() {
      _isBusy = false;
      _progressTitle = 'Konversi selesai';
      _progressSummary = failureCount == 0
          ? '$successCount file berhasil dikonversi.'
          : '$successCount berhasil, $failureCount gagal.';
    });
  }

  Future<void> _saveAllToDirectory() async {
    final unsaved = _unsavedDoneItems;
    final toSave = unsaved.isNotEmpty ? unsaved : _doneItems;
    if (_isBusy || toSave.isEmpty) return;

    setState(() {
      _globalError = null;
      _isBusy = true;
      _progressTitle = 'Membuka pemilih folder...';
      _progressCompleted = 0;
      _progressTotal = 0;
      _progressSummary = null;
    });

    final String? directoryHandle;
    try {
      directoryHandle = await DirectorySaver.pickDirectory();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        _progressTitle = null;
        _globalError = 'Gagal membuka pemilih folder: ${_formatError(error)}';
      });
      return;
    }

    if (!mounted) return;

    if (directoryHandle == null) {
      setState(() {
        _isBusy = false;
        _progressTitle = null;
      });
      return;
    }

    setState(() {
      _progressTitle = 'Menyimpan file ke folder...';
      _progressCompleted = 0;
      _progressTotal = toSave.length;
    });

    var savedCount = 0;
    var failedCount = 0;

    for (final item in toSave) {
      if (!mounted) return;

      final sourcePath = item.convertedOutputPath;
      final fileName = item.convertedFileName;
      final format = item.convertedFormat;
      if (sourcePath == null || fileName == null || format == null) {
        failedCount++;
        setState(() {
          item.saveError = 'File sementara tidak tersedia.';
          _progressCompleted++;
        });
        continue;
      }

      try {
        final actualName = await DirectorySaver.copyFileToDirectory(
          directoryHandle: directoryHandle,
          sourcePath: sourcePath,
          fileName: fileName,
          mimeType: _mimeTypeForFormat(format),
        );

        if (!mounted) return;
        savedCount++;
        setState(() {
          item.savedFileName = actualName;
          item.saveError = null;
          _progressCompleted++;
        });
      } catch (error) {
        if (!mounted) return;
        failedCount++;
        setState(() {
          item.saveError = _formatError(error);
          _progressCompleted++;
        });
      }
    }

    if (!mounted) return;

    final summary = failedCount == 0
        ? '$savedCount file berhasil disimpan ke folder tujuan.'
        : '$savedCount tersimpan, $failedCount gagal disimpan.';

    setState(() {
      _isBusy = false;
      _progressTitle = 'Penyimpanan selesai';
      _progressSummary = summary;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(summary)),
    );
  }

  void _onTargetChanged(_BatchItem item, String? value) {
    if (_isBusy || value == null || value == item.selectedTarget) return;

    final previousOutput = item.convertedOutputPath;
    if (previousOutput != null) {
      unawaited(_deleteFileIfExists(previousOutput));
    }

    setState(() {
      item.selectedTarget = value;
      item.status = _ConversionStatus.waiting;
      item.errorMessage = null;
      item.convertedOutputPath = null;
      item.convertedFileName = null;
      item.convertedFormat = null;
      item.convertedFileSize = null;
      item.savedFileName = null;
      item.saveError = null;
      _globalError = null;
    });
  }

  void _removeItem(_BatchItem item) {
    if (_isBusy) return;

    final pathToClean = item.convertedOutputPath;
    if (pathToClean != null) {
      unawaited(_deleteFileIfExists(pathToClean));
    }

    setState(() {
      _items.removeWhere((element) => element.id == item.id);
      if (_items.isEmpty) {
        _progressTitle = null;
        _progressCompleted = 0;
        _progressTotal = 0;
        _progressSummary = null;
        _globalError = null;
      }
    });
  }

  void _clearAllItems() {
    if (_isBusy) return;

    for (final item in _items) {
      final pathToClean = item.convertedOutputPath;
      if (pathToClean != null) {
        unawaited(_deleteFileIfExists(pathToClean));
      }
    }

    setState(() {
      _items.clear();
      _progressTitle = null;
      _progressCompleted = 0;
      _progressTotal = 0;
      _progressSummary = null;
      _globalError = null;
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

  String _reserveUniqueName(String desiredName, Set<String> usedNamesLower) {
    if (usedNamesLower.add(desiredName.toLowerCase())) {
      return desiredName;
    }

    final (stem, ext) = DirectorySaver.splitFileName(desiredName);
    var counter = 1;
    while (true) {
      final candidate = '$stem ($counter)$ext';
      if (usedNamesLower.add(candidate.toLowerCase())) {
        return candidate;
      }
      counter++;
    }
  }

  String _baseNameWithoutExtension(String fileName) {
    final (stem, _) = DirectorySaver.splitFileName(fileName);
    return stem;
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

    final readyToConvert = _convertibleItems;
    final doneItems = _doneItems;
    final unsavedItems = _unsavedDoneItems;

    final canConvert = !_isBusy && readyToConvert.isNotEmpty;
    final canSave = !_isBusy && doneItems.isNotEmpty;

    final saveLabel = unsavedItems.isNotEmpty
        ? 'Simpan (${unsavedItems.length})'
        : 'Simpan Lagi (${doneItems.length})';
    final convertLabel = readyToConvert.isNotEmpty
        ? 'Convert (${readyToConvert.length})'
        : 'Convert';

    return Scaffold(
      appBar: AppBar(
        title: const Text('XCX Converter'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              'Konversi satu atau banyak file PNG, JPG, WebP, CSV, JSON, ZIP, TAR.GZ, dan TGZ secara lokal.',
              style: textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),

            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isBusy ? null : _pickFiles,
                    icon: const Icon(Icons.upload_file_outlined),
                    label: Text(_items.isEmpty ? 'Pilih File' : 'Tambah File'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
                if (_items.isNotEmpty) ...[
                  const SizedBox(width: 12),
                  TextButton.icon(
                    onPressed: _isBusy ? null : _clearAllItems,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Hapus'),
                  ),
                ],
              ],
            ),

            if (_progressTitle != null) ...[
              const SizedBox(height: 16),
              _ProgressCard(
                title: _progressTitle!,
                completed: _progressCompleted,
                total: _progressTotal,
                summary: _progressSummary,
                isBusy: _isBusy,
              ),
            ],

            if (_globalError != null) ...[
              const SizedBox(height: 16),
              _StatusBanner(
                icon: Icons.error_outline,
                title: 'Terjadi kesalahan',
                message: _globalError!,
                backgroundColor: colorScheme.errorContainer,
                foregroundColor: colorScheme.onErrorContainer,
              ),
            ],

            const SizedBox(height: 16),

            if (_items.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 40),
                child: Column(
                  children: [
                    Icon(
                      Icons.collections_outlined,
                      size: 48,
                      color: colorScheme.outline,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Belum ada file dipilih.',
                      style: textTheme.titleSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Pilih satu atau lebih file untuk mulai konversi.',
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              )
            else
              for (final item in _items) ...[
                _BatchItemCard(
                  key: ValueKey('batch-item-${item.id}'),
                  item: item,
                  fileSizeLabel: _formatBytes(item.fileSize),
                  convertedSizeLabel: _formatBytes(item.convertedFileSize),
                  enabled: !_isBusy,
                  onTargetChanged: (value) => _onTargetChanged(item, value),
                  onRemove: () => _removeItem(item),
                ),
                const SizedBox(height: 12),
              ],
          ],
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
            child: doneItems.isNotEmpty
                ? Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: canSave ? _saveAllToDirectory : null,
                          icon: const Icon(Icons.folder_open_outlined),
                          label: Text(saveLabel),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: canConvert ? _convertQueue : null,
                          icon: const Icon(Icons.sync_outlined),
                          label: Text(convertLabel),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                      ),
                    ],
                  )
                : SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: canConvert ? _convertQueue : null,
                      icon: const Icon(Icons.sync_outlined),
                      label: Text(convertLabel),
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

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({
    required this.title,
    required this.completed,
    required this.total,
    required this.summary,
    required this.isBusy,
  });

  final String title;
  final int completed;
  final int total;
  final String? summary;
  final bool isBusy;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final hasRatio = total > 0;
    final progressValue = hasRatio ? (completed / total).clamp(0.0, 1.0) : null;

    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (isBusy) ...[
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  ),
                  const SizedBox(width: 10),
                ] else ...[
                  Icon(
                    Icons.task_alt_outlined,
                    size: 18,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    title,
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (hasRatio)
                  Text(
                    '$completed/$total',
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colorScheme.primary,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(value: progressValue),
            if (summary != null) ...[
              const SizedBox(height: 8),
              Text(
                summary!,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BatchItemCard extends StatelessWidget {
  const _BatchItemCard({
    super.key,
    required this.item,
    required this.fileSizeLabel,
    required this.convertedSizeLabel,
    required this.enabled,
    required this.onTargetChanged,
    required this.onRemove,
  });

  final _BatchItem item;
  final String fileSizeLabel;
  final String convertedSizeLabel;
  final bool enabled;
  final ValueChanged<String?> onTargetChanged;
  final VoidCallback onRemove;

  Widget _buildPreview(ColorScheme colorScheme) {
    final lowerName = item.fileName.toLowerCase();
    final ext = p.extension(lowerName);
    if (lowerName.endsWith('.tar.gz') || ext == '.tgz' || ext == '.zip') {
      return Icon(
        Icons.folder_zip_outlined,
        size: 26,
        color: colorScheme.primary,
      );
    }
    if (ext == '.csv') {
      return Icon(
        Icons.table_chart_outlined,
        size: 26,
        color: colorScheme.primary,
      );
    }
    if (ext == '.json') {
      return Icon(
        Icons.data_object_outlined,
        size: 26,
        color: colorScheme.primary,
      );
    }
    if (item.inputPath.isEmpty) {
      return Icon(
        Icons.broken_image_outlined,
        size: 26,
        color: colorScheme.error,
      );
    }
    return Image.file(
      File(item.inputPath),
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    width: 48,
                    height: 48,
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
                        item.fileName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            fileSizeLabel,
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          _StatusBadge(status: item.status),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: enabled ? onRemove : null,
                  icon: const Icon(Icons.close, size: 20),
                  tooltip: 'Hapus dari daftar',
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),

            if (item.targets.isNotEmpty) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: ValueKey('item-target-${item.id}-${item.selectedTarget}'),
                initialValue: item.targets.contains(item.selectedTarget)
                    ? item.selectedTarget
                    : null,
                isDense: true,
                decoration: const InputDecoration(
                  labelText: 'Format tujuan',
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
                hint: const Text('Pilih format tujuan'),
                items: item.targets
                    .map(
                      (format) => DropdownMenuItem<String>(
                        value: format,
                        child: Text(format.toUpperCase()),
                      ),
                    )
                    .toList(),
                onChanged: enabled ? onTargetChanged : null,
              ),
            ],

            if (item.status == _ConversionStatus.done &&
                item.convertedFileName != null) ...[
              const SizedBox(height: 10),
              Text(
                'Hasil: ${item.convertedFileName} ($convertedSizeLabel)',
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],

            if (item.savedFileName != null) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  Icon(
                    Icons.check_circle_outline,
                    size: 14,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Tersimpan: ${item.savedFileName}',
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],

            if (item.errorMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                item.errorMessage!,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                ),
              ),
            ],

            if (item.saveError != null) ...[
              const SizedBox(height: 4),
              Text(
                'Gagal menyimpan: ${item.saveError!}',
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.status});

  final _ConversionStatus status;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final (label, bgColor, fgColor, icon) = switch (status) {
      _ConversionStatus.waiting => (
        'Menunggu',
        colorScheme.surfaceContainerHighest,
        colorScheme.onSurfaceVariant,
        Icons.schedule_outlined,
      ),
      _ConversionStatus.processing => (
        'Proses',
        colorScheme.secondaryContainer,
        colorScheme.onSecondaryContainer,
        null,
      ),
      _ConversionStatus.done => (
        'Selesai',
        colorScheme.primaryContainer,
        colorScheme.onPrimaryContainer,
        Icons.check_circle_outline,
      ),
      _ConversionStatus.failed => (
        'Gagal',
        colorScheme.errorContainer,
        colorScheme.onErrorContainer,
        Icons.error_outline,
      ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null)
            Icon(icon, size: 13, color: fgColor)
          else
            SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: fgColor,
              ),
            ),
          const SizedBox(width: 4),
          Text(
            label,
            style: textTheme.labelSmall?.copyWith(
              color: fgColor,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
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
