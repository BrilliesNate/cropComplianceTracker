import 'dart:convert';
import 'dart:typed_data';

import 'package:cropCompliance/models/employee_model.dart';
import 'package:cropCompliance/providers/locale_provider.dart';
import 'package:cropCompliance/providers/payslip_provider.dart';
import 'package:cropCompliance/views/payslip/utils/employee_import.dart';
import 'package:cropCompliance/views/payslip/utils/pdf_downloader.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

/// Bulk employee import for one farm: choose a CSV / Excel export (VIP or
/// any payroll system), match its columns, check every row, import.
class EmployeeImportDialog extends StatefulWidget {
  final String companyId;
  final String companyName;
  final PayslipProvider provider;

  const EmployeeImportDialog({
    super.key,
    required this.companyId,
    required this.companyName,
    required this.provider,
  });

  /// Opens the dialog; returns how many employees were saved.
  static Future<int?> show(BuildContext context,
          {required String companyId,
          required String companyName,
          required PayslipProvider provider}) =>
      showDialog<int>(
        context: context,
        barrierDismissible: false,
        builder: (_) => EmployeeImportDialog(
            companyId: companyId, companyName: companyName, provider: provider),
      );

  @override
  State<EmployeeImportDialog> createState() => _EmployeeImportDialogState();
}

enum _Step { pick, review, importing, done }

class _EmployeeImportDialogState extends State<EmployeeImportDialog> {
  static const _green = Color(0xFF2E7D32);

  _Step _step = _Step.pick;
  String? _fileName;
  String? _readError;
  ImportTable _table = const [];
  int _headerRow = 0;
  Map<ImportField, int> _mapping = {};
  List<ImportRow> _rows = const [];
  final _defaultRate = TextEditingController();
  bool _updateExisting = true;
  bool _problemsOnly = false;
  bool _mappingOpen = false;

  // Import progress / result
  List<EmployeeModel> _toSave = const [];
  int _done = 0;
  int _savedNew = 0;
  int _savedUpdated = 0;
  String? _importError;
  int _totalSaved = 0;

  @override
  void dispose() {
    _defaultRate.dispose();
    super.dispose();
  }

  List<String> get _header => _table.isEmpty ? const [] : _table[_headerRow];

  int get _columnCount =>
      _table.fold<int>(0, (m, r) => r.length > m ? r.length : m);

  // ── File ────────────────────────────────────────────────────────────────

  Future<void> _pickFile() async {
    final r = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'csv', 'txt', 'xls'],
      withData: true,
    );
    final f = r?.files.single;
    if (f == null || f.bytes == null) return;
    _load(f.bytes!, f.name);
  }

  void _load(Uint8List bytes, String name) {
    try {
      final table = readImportTable(bytes, name);
      if (table.length < 2) {
        setState(() {
          _fileName = name;
          _readError = context.l10n.impNoRows;
        });
        return;
      }
      final h = detectHeader(table);
      setState(() {
        _fileName = name;
        _readError = null;
        _table = table;
        _headerRow = h.headerRow;
        _mapping = h.mapping;
        _mappingOpen = !_hasRequiredColumns;
        _step = _Step.review;
      });
      _rebuild();
    } on ImportReadException catch (e) {
      setState(() {
        _fileName = name;
        _readError = e.message;
      });
    } catch (e) {
      setState(() {
        _fileName = name;
        _readError = context.l10n.impCantRead;
      });
    }
  }

  Future<void> _downloadTemplate() async {
    await triggerFileDownload(
      buildImportTemplate(),
      context.l10n.impTemplateFile,
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', // l10n-ignore: MIME type
    );
  }

  Future<void> _downloadRowsToFix() async {
    final bad = _rows.where((r) => r.status == ImportRowStatus.error).toList();
    final csv = rowsToFixCsv(_header, bad);
    await triggerFileDownload(
      Uint8List.fromList(utf8.encode('﻿$csv')),
      context.l10n.impRowsToFixFile,
      'text/csv', // l10n-ignore: MIME type
    );
  }

  // ── Checking ────────────────────────────────────────────────────────────

  bool get _hasName =>
      _mapping.containsKey(ImportField.fullName) ||
      _mapping.containsKey(ImportField.firstName) ||
      _mapping.containsKey(ImportField.surname);

  bool get _hasRequiredColumns =>
      _hasName && _mapping.containsKey(ImportField.idNumber);

  double? get _defaultRateValue => parseAmount(_defaultRate.text);

  void _rebuild() {
    setState(() {
      _rows = buildImportRows(
        table: _table,
        headerRow: _headerRow,
        mapping: _mapping,
        companyId: widget.companyId,
        existing: widget.provider.employees
            .where((e) => e.companyId == widget.companyId)
            .toList(),
        defaultRate: _defaultRateValue,
        updateExisting: _updateExisting,
      );
    });
  }

  int _count(ImportRowStatus s) => _rows.where((r) => r.status == s).length;
  int get _willSave => _rows.where((r) => r.willSave).length;
  bool get _anyMissingRate =>
      !_mapping.containsKey(ImportField.hourlyRate) ||
      _rows.any((r) {
        final c = _mapping[ImportField.hourlyRate]!;
        return c >= r.cells.length || r.cells[c].trim().isEmpty;
      });

  // ── Import ──────────────────────────────────────────────────────────────

  Future<void> _import({bool resume = false}) async {
    if (!resume) {
      _toSave = [
        for (final r in _rows)
          if (r.willSave) r.employee!
      ];
      _done = 0;
      _savedNew = 0;
      _savedUpdated = 0;
    }
    final remaining = _toSave.sublist(_done);
    setState(() {
      _step = _Step.importing;
      _importError = null;
    });
    final start = _done;
    final saved =
        await widget.provider.importEmployees(remaining, onProgress: (n) {
      if (mounted) setState(() => _done = start + n);
    });
    final batch = remaining.take(saved);
    _savedNew += batch.where((e) => e.id.isEmpty).length;
    _savedUpdated += batch.where((e) => e.id.isNotEmpty).length;
    _totalSaved = _savedNew + _savedUpdated;
    if (!mounted) return;
    setState(() {
      _done = start + saved;
      _importError = _done < _toSave.length
          ? (widget.provider.error ?? '?')
          : null; // l10n-ignore: unknown error
      _step = _Step.done;
    });
  }

  // ── UI ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxWidth: 920, maxHeight: size.height * 0.9),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _title(),
            const Divider(height: 1),
            Flexible(child: _body()),
            const Divider(height: 1),
            _actions(),
          ],
        ),
      ),
    );
  }

  Widget _title() => Padding(
        padding: const EdgeInsets.fromLTRB(22, 18, 12, 14),
        child: Row(children: [
          const Icon(Icons.group_add_outlined, color: _green),
          const SizedBox(width: 10),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.l10n.impTitle,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.bold)),
              Text(context.l10n.impIntoFarm(widget.companyName),
                  style:
                      TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
            ]),
          ),
          if (_step != _Step.importing)
            IconButton(
              tooltip: context.l10n.commonClose,
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.pop(
                  context, _step == _Step.done ? _totalSaved : null),
            ),
        ]),
      );

  Widget _body() {
    switch (_step) {
      case _Step.pick:
        return _pickBody();
      case _Step.review:
        return _reviewBody();
      case _Step.importing:
        return _importingBody();
      case _Step.done:
        return _doneBody();
    }
  }

  Widget _pickBody() => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 22),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(context.l10n.impPickIntro,
              style: const TextStyle(fontSize: 14, height: 1.45)),
          const SizedBox(height: 14),
          _tip(Icons.lightbulb_outline, context.l10n.impPickVipTip),
          const SizedBox(height: 8),
          _tip(Icons.view_column_outlined, context.l10n.impPickColumnsTip),
          const SizedBox(height: 8),
          _tip(Icons.verified_outlined, context.l10n.impPickCheckTip),
          const SizedBox(height: 22),
          Wrap(spacing: 10, runSpacing: 10, children: [
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: _green),
              onPressed: _pickFile,
              icon: const Icon(Icons.upload_file, size: 18),
              label: Text(context.l10n.impChooseFile),
            ),
            OutlinedButton.icon(
              onPressed: _downloadTemplate,
              icon: const Icon(Icons.download_outlined, size: 18),
              label: Text(context.l10n.impDownloadTemplate),
            ),
          ]),
          if (_readError != null) ...[
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: BorderRadius.circular(8),
              ),
              child:
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.error_outline, color: Colors.red.shade700, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                      '${_fileName ?? ''}: $_readError', // l10n-ignore: file name + message
                      style:
                          TextStyle(color: Colors.red.shade900, fontSize: 13)),
                ),
              ]),
            ),
          ],
        ]),
      );

  Widget _tip(IconData icon, String text) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Colors.grey.shade700),
          const SizedBox(width: 8),
          Expanded(
              child: Text(text,
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade800))),
        ],
      );

  Widget _reviewBody() {
    final shown = _problemsOnly
        ? _rows
            .where((r) =>
                r.status == ImportRowStatus.error ||
                r.status == ImportRowStatus.warning ||
                r.warnings.isNotEmpty)
            .toList()
        : _rows;
    final existingCount = _rows.where((r) => r.existing != null).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 12, 22, 4),
          child: Row(children: [
            const Icon(Icons.description_outlined, size: 18),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                  context.l10n.impFileSummary(
                      _fileName ?? '', _rows.length), // l10n-ignore: values
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ]),
        ),
        _mappingPanel(),
        if (!_hasRequiredColumns)
          _banner(Colors.red, context.l10n.impNeedColumns)
        else ...[
          if (_anyMissingRate) _defaultRateRow(),
          if (existingCount > 0) _existingRow(existingCount),
          _summaryChips(),
        ],
        const Divider(height: 1),
        Expanded(
          child: shown.isEmpty
              ? Center(
                  child: Text(
                      _problemsOnly
                          ? context.l10n.impNoProblems
                          : context.l10n.impNoRows,
                      style: TextStyle(color: Colors.grey.shade600)))
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: shown.length,
                  separatorBuilder: (_, __) =>
                      Divider(height: 1, color: Colors.grey.shade200),
                  itemBuilder: (_, i) => _rowTile(shown[i]),
                ),
        ),
      ],
    );
  }

  Widget _banner(MaterialColor c, String text) => Container(
        margin: const EdgeInsets.fromLTRB(22, 8, 22, 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            color: c.shade50, borderRadius: BorderRadius.circular(8)),
        child: Row(children: [
          Icon(Icons.info_outline, size: 18, color: c.shade800),
          const SizedBox(width: 8),
          Expanded(
              child: Text(text,
                  style: TextStyle(fontSize: 13, color: c.shade900))),
        ]),
      );

  Widget _mappingPanel() {
    String colLabel(int c) {
      final letter = c < 26
          ? String.fromCharCode(65 + c)
          : '${String.fromCharCode(64 + c ~/ 26)}${String.fromCharCode(65 + c % 26)}';
      final h = c < _header.length ? _header[c].trim() : '';
      return h.isEmpty
          ? context.l10n.impColumnLetter(letter)
          : '$letter · $h'; // l10n-ignore: column letter + header
    }

    final cols = _columnCount;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: ExpansionTile(
        key: ValueKey('map$_mappingOpen'),
        initiallyExpanded: _mappingOpen,
        onExpansionChanged: (v) => _mappingOpen = v,
        tilePadding: const EdgeInsets.symmetric(horizontal: 8),
        title: Text(context.l10n.impMatchColumns,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        subtitle: Text(
            context.l10n
                .impMatchedCount(_mapping.length, ImportField.values.length),
            style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
        childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
        children: [
          Row(children: [
            Text(context.l10n.impHeaderRow,
                style: const TextStyle(fontSize: 13)),
            const SizedBox(width: 10),
            DropdownButton<int>(
              value: _headerRow,
              isDense: true,
              items: [
                for (var r = 0; r < _table.length && r < 15; r++)
                  DropdownMenuItem(
                    value: r,
                    child: Text(
                        context.l10n.impRowN(
                            r + 1,
                            _table[r]
                                .where((c) => c.isNotEmpty)
                                .take(3)
                                .join(', ')),
                        overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (v) {
                if (v == null) return;
                _headerRow = v;
                _mapping = guessMapping(_table[v]);
                _rebuild();
              },
            ),
          ]),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 8,
            children: [
              for (final f in ImportField.values)
                SizedBox(
                  width: 270,
                  child: Row(children: [
                    SizedBox(
                      width: 110,
                      child:
                          Text(f.label, style: const TextStyle(fontSize: 12.5)),
                    ),
                    Expanded(
                      child: DropdownButton<int?>(
                        isExpanded: true,
                        isDense: true,
                        value: _mapping[f],
                        hint: Text(context.l10n.impNotInFile,
                            style: TextStyle(
                                fontSize: 12.5, color: Colors.grey.shade500)),
                        items: [
                          DropdownMenuItem<int?>(
                              value: null,
                              child: Text(context.l10n.impNotInFile,
                                  style: const TextStyle(fontSize: 12.5))),
                          for (var c = 0; c < cols; c++)
                            DropdownMenuItem<int?>(
                                value: c,
                                child: Text(colLabel(c),
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12.5))),
                        ],
                        onChanged: (v) {
                          if (v == null) {
                            _mapping.remove(f);
                          } else {
                            // One column feeds one field.
                            _mapping.removeWhere((_, c) => c == v);
                            _mapping[f] = v;
                          }
                          _rebuild();
                        },
                      ),
                    ),
                  ]),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _defaultRateRow() => Padding(
        padding: const EdgeInsets.fromLTRB(22, 4, 22, 4),
        child: Row(children: [
          Expanded(
            child: Text(context.l10n.impDefaultRateLabel,
                style: const TextStyle(fontSize: 13)),
          ),
          SizedBox(
            width: 110,
            child: TextField(
              controller: _defaultRate,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                isDense: true,
                prefixText: 'R ', // l10n-ignore: currency symbol
                hintText: '30.23', // l10n-ignore: example amount
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) => _rebuild(),
            ),
          ),
        ]),
      );

  Widget _existingRow(int n) => Padding(
        padding: const EdgeInsets.fromLTRB(22, 4, 22, 4),
        child: Row(children: [
          Expanded(
            child: Text(context.l10n.impExistingLabel(n),
                style: const TextStyle(fontSize: 13)),
          ),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                  value: true, label: Text(context.l10n.impUpdateThem)),
              ButtonSegment(
                  value: false, label: Text(context.l10n.impSkipThem)),
            ],
            selected: {_updateExisting},
            onSelectionChanged: (v) {
              _updateExisting = v.first;
              _rebuild();
            },
          ),
        ]),
      );

  Widget _summaryChips() {
    final ready = _count(ImportRowStatus.ready);
    final warn = _count(ImportRowStatus.warning);
    final upd = _count(ImportRowStatus.update);
    final err = _count(ImportRowStatus.error);
    final skipEx = _count(ImportRowStatus.skipExisting);
    Widget chip(Color c, IconData i, String t) => Chip(
          visualDensity: VisualDensity.compact,
          avatar: Icon(i, size: 16, color: c),
          label: Text(t, style: const TextStyle(fontSize: 12.5)),
          side: BorderSide(color: c.withValues(alpha: 0.35)),
          backgroundColor: c.withValues(alpha: 0.07),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 6, 22, 8),
      child: Row(children: [
        Expanded(
          child: Wrap(spacing: 8, runSpacing: 6, children: [
            chip(_green, Icons.check_circle_outline,
                context.l10n.impChipNew(ready + warn)),
            if (upd > 0)
              chip(Colors.blue.shade700, Icons.sync,
                  context.l10n.impChipUpdate(upd)),
            if (warn > 0)
              chip(Colors.orange.shade800, Icons.warning_amber_rounded,
                  context.l10n.impChipWarn(warn)),
            if (err + skipEx > 0)
              chip(Colors.red.shade700, Icons.block,
                  context.l10n.impChipSkip(err + skipEx)),
          ]),
        ),
        FilterChip(
          label: Text(context.l10n.impProblemsOnly,
              style: const TextStyle(fontSize: 12.5)),
          selected: _problemsOnly,
          onSelected: (v) => setState(() => _problemsOnly = v),
        ),
      ]),
    );
  }

  Widget _rowTile(ImportRow r) {
    final (Color c, IconData icon) = switch (r.status) {
      ImportRowStatus.ready => (_green, Icons.check_circle),
      ImportRowStatus.warning => (
          Colors.orange.shade800,
          Icons.warning_amber_rounded
        ),
      ImportRowStatus.update => (Colors.blue.shade700, Icons.sync),
      ImportRowStatus.skipExisting => (
          Colors.grey.shade600,
          Icons.remove_circle_outline
        ),
      ImportRowStatus.error => (Colors.red.shade700, Icons.block),
    };
    final e = r.employee;
    final notes = [
      ...r.errors,
      ...r.warnings,
      if (r.status == ImportRowStatus.update)
        context.l10n.impUpdatesExisting(r.existing!.name),
      if (r.status == ImportRowStatus.skipExisting)
        context.l10n.impSkippedExisting,
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 7),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 18, color: c),
        const SizedBox(width: 10),
        SizedBox(
          width: 58,
          child: Text(context.l10n.impLine(r.line),
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
        ),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 14, runSpacing: 2, children: [
              Text(
                  e?.name ??
                      (r.cells.where((x) => x.isNotEmpty).take(2).join(' ')),
                  style: const TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.w600)),
              if (e != null) ...[
                Text(e.idNumber,
                    style:
                        TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
                Text(
                    'R ${e.normalHourlyRate.toStringAsFixed(2)}', // l10n-ignore: currency amount
                    style:
                        TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
                Text(e.employmentType.label,
                    style:
                        TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
                if (e.jobDescription.isNotEmpty)
                  Text(e.jobDescription,
                      style: TextStyle(
                          fontSize: 12.5, color: Colors.grey.shade700)),
              ],
            ]),
            for (final n in notes)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(n,
                    style: TextStyle(
                        fontSize: 12,
                        color: r.errors.contains(n)
                            ? Colors.red.shade800
                            : Colors.grey.shade800)),
              ),
          ]),
        ),
      ]),
    );
  }

  Widget _importingBody() {
    final total = _toSave.length;
    return Padding(
      padding: const EdgeInsets.all(36),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        LinearProgressIndicator(
            value: total == 0 ? null : _done / total,
            color: _green,
            minHeight: 6),
        const SizedBox(height: 16),
        Text(context.l10n.impImporting(_done, total),
            style: const TextStyle(fontSize: 14)),
      ]),
    );
  }

  Widget _doneBody() {
    final skipped = _rows.where((r) => !r.willSave).length;
    final errors = _count(ImportRowStatus.error);
    final ok = _importError == null;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 26, 28, 22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(ok ? Icons.check_circle : Icons.error_outline,
              size: 34, color: ok ? _green : Colors.orange.shade800),
          const SizedBox(width: 12),
          Expanded(
            child: Text(context.l10n.impDoneTitle(_totalSaved),
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
        ]),
        const SizedBox(height: 10),
        Text(context.l10n.impDoneDetail(_savedNew, _savedUpdated),
            style: const TextStyle(fontSize: 14)),
        if (!ok) ...[
          const SizedBox(height: 14),
          _banner(
              Colors.orange,
              context.l10n
                  .impPartialFail(_toSave.length - _done, _importError!)),
        ],
        if (skipped > 0) ...[
          const SizedBox(height: 14),
          Text(
              errors > 0
                  ? '${context.l10n.impSkippedNote(skipped)} ${context.l10n.impFixHint}' // l10n-ignore: joins two texts
                  : context.l10n.impSkippedNote(skipped),
              style: TextStyle(fontSize: 13.5, color: Colors.grey.shade800)),
        ],
      ]),
    );
  }

  Widget _actions() {
    final errors = _count(ImportRowStatus.error);
    final buttons = <Widget>[];
    switch (_step) {
      case _Step.pick:
        buttons.add(TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.commonCancel)));
        break;
      case _Step.review:
        buttons.addAll([
          TextButton.icon(
            onPressed: _pickFile,
            icon: const Icon(Icons.swap_horiz, size: 18),
            label: Text(context.l10n.impOtherFile),
          ),
          if (errors > 0)
            TextButton.icon(
              onPressed: _downloadRowsToFix,
              icon: const Icon(Icons.download_outlined, size: 18),
              label: Text(context.l10n.impDownloadToFix(errors)),
            ),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: _green),
            onPressed: _hasRequiredColumns && _willSave > 0 ? _import : null,
            icon: const Icon(Icons.group_add, size: 18),
            label: Text(context.l10n.impImportN(_willSave)),
          ),
        ]);
        break;
      case _Step.importing:
        break;
      case _Step.done:
        buttons.addAll([
          if (_importError != null)
            OutlinedButton.icon(
              onPressed: () => _import(resume: true),
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(context.l10n.impTryRest),
            ),
          if (errors > 0)
            TextButton.icon(
              onPressed: _downloadRowsToFix,
              icon: const Icon(Icons.download_outlined, size: 18),
              label: Text(context.l10n.impDownloadToFix(errors)),
            ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _green),
            onPressed: () => Navigator.pop(context, _totalSaved),
            child: Text(context.l10n.commonDone),
          ),
        ]);
        break;
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: 8,
        children: buttons,
      ),
    );
  }
}
