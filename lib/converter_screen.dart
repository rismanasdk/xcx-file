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
    'xlsx',
    'zip',
    'tar.gz',
    'gz',
    'tgz',
  ];

  static const List<(String group, IconData icon, List<String> formats)>
  _supportedFormatGroups = [
    ('Gambar', Icons.image_outlined, ['PNG', 'JPG', 'WebP']),
    ('Data', Icons.table_chart_outlined, ['CSV', 'JSON', 'XLSX']),
    ('Arsip', Icons.folder_zip_outlined, ['ZIP', 'TAR.GZ', 'TGZ']),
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

  List<_BatchItem> get _readableItems =>
      _items.where((item) => item.targets.isNotEmpty).toList();

  /// Returns the shared target format list when there are at least 2 readable
  /// files and all of them support the exact same set of output formats.
  List<String>? get _commonBatchTargets {
    final readable = _readableItems;
    if (readable.length < 2) return null;

    final reference = readable.first.targets;
    final referenceKey = _targetsSignature(reference);

    for (final item in readable.skip(1)) {
      if (_targetsSignature(item.targets) != referenceKey) {
        return null;
      }
    }
    return reference;
  }

  String? get _commonSelectedTarget {
    final readable = _readableItems;
    if (readable.isEmpty) return null;
    final first = readable.first.selectedTarget;
    if (first == null) return null;
    for (final item in readable.skip(1)) {
      if (item.selectedTarget != first) return null;
    }
    return first;
  }

  String _targetsSignature(List<String> targets) {
    final normalized = targets.map((t) => t.toLowerCase()).toList()..sort();
    return normalized.join('|');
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
        int? fileSize;
        try {
          fileSize = file.lengthSync() ?? await file.length();
        } catch (_) {
          fileSize = null;
        }

        if (inputPath == null || inputPath.isEmpty) {
          newItems.add(
            _BatchItem(
              id: _nextItemId++,
              inputPath: '',
              fileName: file.name,
              fileSize: fileSize,
              targets: const [],
              status: _ConversionStatus.failed,
              errorMessage:
                  'Lokasi file tidak dapat diakses oleh aplikasi.',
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
                      'File tidak dapat dibaca atau format belum didukung.',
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

    _resetItemForTarget(item, value);
    setState(() {
      _globalError = null;
    });
  }

  void _onBulkTargetChanged(String? value) {
    if (_isBusy || value == null) return;

    final readable = _readableItems;
    for (final item in readable) {
      if (item.targets.contains(value) && item.selectedTarget != value) {
        _resetItemForTarget(item, value);
      }
    }

    setState(() {
      _globalError = null;
    });
  }

  void _resetItemForTarget(_BatchItem item, String target) {
    final previousOutput = item.convertedOutputPath;
    if (previousOutput != null) {
      unawaited(_deleteFileIfExists(previousOutput));
    }

    item.selectedTarget = target;
    item.status = _ConversionStatus.waiting;
    item.errorMessage = null;
    item.convertedOutputPath = null;
    item.convertedFileName = null;
    item.convertedFormat = null;
    item.convertedFileSize = null;
    item.savedFileName = null;
    item.saveError = null;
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
      'xlsx' =>
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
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
    final commonTargets = _commonBatchTargets;
    final commonSelected = _commonSelectedTarget;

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
        title: const Text('XCX'),
      ),
      body: SafeArea(
        child: _items.isEmpty
            ? _EmptyStateView(
                isBusy: _isBusy,
                progressTitle: _progressTitle,
                progressCompleted: _progressCompleted,
                progressTotal: _progressTotal,
                globalError: _globalError,
                formatGroups: _supportedFormatGroups,
                onPickFiles: _pickFiles,
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isBusy ? null : _pickFiles,
                          icon: const Icon(Icons.add_rounded),
                          label: const Text(
                            'Tambah file',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton.icon(
                        onPressed: _isBusy ? null : _clearAllItems,
                        icon: const Icon(Icons.delete_sweep_outlined),
                        label: const Text('Hapus semua'),
                        style: TextButton.styleFrom(
                          foregroundColor: colorScheme.error,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                        ),
                      ),
                    ],
                  ),

                  if (commonTargets != null) ...[
                    const SizedBox(height: 12),
                    Card(
                      elevation: 0,
                      color: colorScheme.surfaceContainerLow,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: colorScheme.outlineVariant),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: DropdownButtonFormField<String>(
                          key: ValueKey(
                            'bulk-target-${_targetsSignature(commonTargets)}-${commonSelected ?? 'none'}',
                          ),
                          initialValue: commonTargets.contains(commonSelected)
                              ? commonSelected
                              : null,
                          isDense: true,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Ubah semua ke',
                            prefixIcon: Icon(Icons.auto_fix_high_outlined),
                            border: OutlineInputBorder(),
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 12,
                            ),
                          ),
                          hint: const Text(
                            'Pilih format untuk semua file',
                            overflow: TextOverflow.ellipsis,
                          ),
                          items: commonTargets
                              .map(
                                (format) => DropdownMenuItem<String>(
                                  value: format,
                                  child: Text(
                                    format.toUpperCase(),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: _isBusy ? null : _onBulkTargetChanged,
                        ),
                      ),
                    ),
                  ],

                  if (_progressTitle != null) ...[
                    const SizedBox(height: 12),
                    _ProgressCard(
                      title: _progressTitle!,
                      completed: _progressCompleted,
                      total: _progressTotal,
                      summary: _progressSummary,
                      isBusy: _isBusy,
                    ),
                  ],

                  if (_globalError != null) ...[
                    const SizedBox(height: 12),
                    _StatusBanner(
                      icon: Icons.error_outline,
                      title: 'Terjadi kesalahan',
                      message: _globalError!,
                      backgroundColor: colorScheme.errorContainer,
                      foregroundColor: colorScheme.onErrorContainer,
                    ),
                  ],

                  const SizedBox(height: 12),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '${_items.length} file dipilih',
                      style: textTheme.labelMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),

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
                    const SizedBox(height: 10),
                  ],
                ],
              ),
      ),
      bottomNavigationBar: _items.isEmpty
          ? null
          : DecoratedBox(
              decoration: BoxDecoration(
                color: colorScheme.surface,
                border: Border(
                  top: BorderSide(color: colorScheme.outlineVariant),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: doneItems.isNotEmpty
                      ? Row(
                          children: [
                            Expanded(
                              child: FilledButton.tonalIcon(
                                onPressed: canSave ? _saveAllToDirectory : null,
                                icon: const Icon(Icons.folder_open_outlined),
                                label: Text(
                                  saveLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 14,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: canConvert ? _convertQueue : null,
                                icon: const Icon(Icons.sync_outlined),
                                label: Text(
                                  convertLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 14,
                                  ),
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
                            label: Text(
                              convertLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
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

class _EmptyStateView extends StatelessWidget {
  const _EmptyStateView({
    required this.isBusy,
    required this.progressTitle,
    required this.progressCompleted,
    required this.progressTotal,
    required this.globalError,
    required this.formatGroups,
    required this.onPickFiles,
  });

  final bool isBusy;
  final String? progressTitle;
  final int progressCompleted;
  final int progressTotal;
  final String? globalError;
  final List<(String group, IconData icon, List<String> formats)> formatGroups;
  final VoidCallback onPickFiles;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 76,
                  height: 76,
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Icon(
                    Icons.transform_rounded,
                    size: 40,
                    color: colorScheme.onPrimaryContainer,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Konversi file secara lokal',
                textAlign: TextAlign.center,
                style: textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Pilih satu atau banyak file sekaligus. Semua proses berjalan langsung di perangkat Anda.',
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 28),

              FilledButton.icon(
                onPressed: isBusy ? null : onPickFiles,
                icon: const Icon(Icons.upload_file_rounded, size: 22),
                label: const Text(
                  'Pilih file',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),

              if (progressTitle != null) ...[
                const SizedBox(height: 16),
                _ProgressCard(
                  title: progressTitle!,
                  completed: progressCompleted,
                  total: progressTotal,
                  summary: null,
                  isBusy: isBusy,
                ),
              ],

              if (globalError != null) ...[
                const SizedBox(height: 16),
                _StatusBanner(
                  icon: Icons.error_outline,
                  title: 'Terjadi kesalahan',
                  message: globalError!,
                  backgroundColor: colorScheme.errorContainer,
                  foregroundColor: colorScheme.onErrorContainer,
                ),
              ],

              const SizedBox(height: 28),
              Card(
                elevation: 0,
                color: colorScheme.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: colorScheme.outlineVariant),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Format yang didukung',
                        style: textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (var i = 0; i < formatGroups.length; i++) ...[
                        _FormatGroupRow(
                          group: formatGroups[i].$1,
                          icon: formatGroups[i].$2,
                          formats: formatGroups[i].$3,
                        ),
                        if (i < formatGroups.length - 1)
                          const SizedBox(height: 10),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FormatGroupRow extends StatelessWidget {
  const _FormatGroupRow({
    required this.group,
    required this.icon,
    required this.formats,
  });

  final String group;
  final IconData icon;
  final List<String> formats;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Icon(icon, size: 18, color: colorScheme.primary),
        const SizedBox(width: 8),
        SizedBox(
          width: 64,
          child: Text(
            group,
            style: textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final format in formats)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    format,
                    style: textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSurface,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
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
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(14),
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
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (hasRatio) ...[
                  const SizedBox(width: 8),
                  Text(
                    '$completed/$total',
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colorScheme.primary,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(value: progressValue),
            ),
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

  Widget _buildTypeIcon(ColorScheme colorScheme) {
    final lowerName = item.fileName.toLowerCase();
    final ext = p.extension(lowerName);
    final isUnreadable = item.targets.isEmpty;

    if (isUnreadable) {
      return Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: colorScheme.errorContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(
          Icons.insert_drive_file_outlined,
          size: 22,
          color: colorScheme.onErrorContainer,
        ),
      );
    }

    final (IconData icon, Color bg, Color fg) = switch (true) {
      _ when lowerName.endsWith('.tar.gz') || ext == '.tgz' || ext == '.zip' =>
        (
          Icons.folder_zip_outlined,
          colorScheme.tertiaryContainer,
          colorScheme.onTertiaryContainer,
        ),
      _ when ext == '.xlsx' => (
        Icons.grid_on_outlined,
        colorScheme.secondaryContainer,
        colorScheme.onSecondaryContainer,
      ),
      _ when ext == '.csv' => (
        Icons.table_chart_outlined,
        colorScheme.secondaryContainer,
        colorScheme.onSecondaryContainer,
      ),
      _ when ext == '.json' => (
        Icons.data_object_outlined,
        colorScheme.secondaryContainer,
        colorScheme.onSecondaryContainer,
      ),
      _ => (
        Icons.image_outlined,
        colorScheme.primaryContainer,
        colorScheme.onPrimaryContainer,
      ),
    };

    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(icon, size: 22, color: fg),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final isUnreadable = item.targets.isEmpty;
    final isXlsx = p.extension(item.fileName).toLowerCase() == '.xlsx';

    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isUnreadable
              ? colorScheme.error.withValues(alpha: 0.45)
              : colorScheme.outlineVariant,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildTypeIcon(colorScheme),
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
                      const SizedBox(height: 6),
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
                const SizedBox(width: 4),
                IconButton(
                  onPressed: enabled ? onRemove : null,
                  icon: const Icon(Icons.close_rounded, size: 20),
                  tooltip: 'Hapus file',
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),

            if (item.targets.isNotEmpty) ...[
              if (isXlsx) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 15,
                      color: colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Hanya sheet pertama yang dikonversi.',
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: ValueKey('item-target-${item.id}-${item.selectedTarget}'),
                initialValue: item.targets.contains(item.selectedTarget)
                    ? item.selectedTarget
                    : null,
                isDense: true,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Format tujuan',
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
                hint: const Text(
                  'Pilih format tujuan',
                  overflow: TextOverflow.ellipsis,
                ),
                items: item.targets
                    .map(
                      (format) => DropdownMenuItem<String>(
                        value: format,
                        child: Text(
                          format.toUpperCase(),
                          overflow: TextOverflow.ellipsis,
                        ),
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
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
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
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],

            if (item.errorMessage != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: colorScheme.errorContainer.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 16,
                      color: colorScheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item.errorMessage!,
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            if (item.saveError != null) ...[
              const SizedBox(height: 6),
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
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(14),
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
