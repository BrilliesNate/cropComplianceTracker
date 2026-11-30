import 'dart:convert';
import 'dart:typed_data';

import 'package:cropCompliance/models/employee_model.dart';
import 'package:cropCompliance/providers/locale_provider.dart';
import 'package:excel/excel.dart';

/// Bulk employee import: reads a CSV or Excel export from any payroll system
/// (VIP, Sage, SimplePay, a spreadsheet…), matches its columns to the
/// add-employee fields, and checks every row before anything is saved.
///
/// Pure (no Firestore, no widgets) so it can be tested on its own.

/// The add-employee fields a column can be matched to.
enum ImportField {
  fullName,
  firstName,
  surname,
  idNumber,
  hourlyRate,
  jobDescription,
  employmentType,
  startDate,
  bankName,
  accountHolder,
  accountNumber,
  branchCode,
  accountType,
}

extension ImportFieldX on ImportField {
  String get label {
    final l = LocaleProvider.instance.l10n;
    switch (this) {
      case ImportField.fullName:
        return l.impFieldFullName;
      case ImportField.firstName:
        return l.impFieldFirstName;
      case ImportField.surname:
        return l.impFieldSurname;
      case ImportField.idNumber:
        return l.impFieldIdNumber;
      case ImportField.hourlyRate:
        return l.impFieldRate;
      case ImportField.jobDescription:
        return l.impFieldJob;
      case ImportField.employmentType:
        return l.impFieldType;
      case ImportField.startDate:
        return l.impFieldStartDate;
      case ImportField.bankName:
        return l.impFieldBank;
      case ImportField.accountHolder:
        return l.impFieldHolder;
      case ImportField.accountNumber:
        return l.impFieldAccountNo;
      case ImportField.branchCode:
        return l.impFieldBranch;
      case ImportField.accountType:
        return l.impFieldAccountType;
    }
  }
}

/// Header names we recognise, compared lower-case with everything but letters
/// and digits removed ("First Name(s)" → "firstnames"). English, Afrikaans and
/// common payroll-export spellings.
const Map<ImportField, List<String>> importSynonyms = {
  ImportField.fullName: [
    'fullname',
    'name',
    'employeename',
    'employee',
    'nameandsurname',
    'namesurname',
    'volnaam',
    'vollenaam',
    'naam',
    'werknemer',
    'naamenvan',
  ],
  ImportField.firstName: [
    'firstname',
    'firstnames',
    'forename',
    'forenames',
    'names',
    'givenname',
    'givennames',
    'voornaam',
    'voorname',
  ],
  ImportField.surname: ['surname', 'lastname', 'familyname', 'van'],
  ImportField.idNumber: [
    'idnumber',
    'id',
    'idno',
    'identitynumber',
    'identityno',
    'saidnumber',
    'said',
    'rsaid',
    'rsaidnumber',
    'idpassport',
    'idpassportnumber',
    'idorpassport',
    'idorpassportnumber',
    'idnommer',
    'identiteitsnommer',
  ],
  ImportField.hourlyRate: [
    'hourlyrate',
    'rate',
    'rateperhour',
    'normalrate',
    'normalhourlyrate',
    'hourly',
    'ratehour',
    'payrate',
    'uurtarief',
    'tarief',
    'normaleuurtarief',
  ],
  ImportField.jobDescription: [
    'jobdescription',
    'jobtitle',
    'job',
    'occupation',
    'position',
    'designation',
    'posbeskrywing',
    'pos',
    'beroep',
  ],
  ImportField.employmentType: [
    'employmenttype',
    'type',
    'permanentseasonal',
    'contracttype',
    'employeetype',
    'nature',
    'natureofemployment',
    'tipe',
    'diensverband',
    'permanentseisoen',
  ],
  ImportField.startDate: [
    'startdate',
    'dateengaged',
    'engagementdate',
    'dateemployed',
    'employmentdate',
    'employmentstartdate',
    'datejoined',
    'joindate',
    'commencementdate',
    'datestarted',
    'begindatum',
    'aanstellingsdatum',
  ],
  ImportField.bankName: ['bank', 'bankname', 'banknaam'],
  ImportField.accountHolder: [
    'accountholder',
    'accountholdername',
    'accountname',
    'nameonaccount',
    'rekeninghouer',
  ],
  ImportField.accountNumber: [
    'accountnumber',
    'accountno',
    'accno',
    'bankaccount',
    'bankaccountnumber',
    'account',
    'rekeningnommer',
    'rekeningno',
  ],
  ImportField.branchCode: [
    'branchcode',
    'branch',
    'branchno',
    'branchnumber',
    'takkode',
    'tak',
  ],
  ImportField.accountType: [
    'accounttype',
    'acctype',
    'bankaccounttype',
    'rekeningtipe',
  ],
};

String normaliseHeader(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// A spreadsheet as rows of trimmed text cells.
typedef ImportTable = List<List<String>>;

class ImportReadException implements Exception {
  final String message;
  ImportReadException(this.message);
  @override
  String toString() => message;
}

/// Reads a .csv / .txt or .xlsx file into rows of text.
ImportTable readImportTable(Uint8List bytes, String fileName) {
  final lower = fileName.toLowerCase();
  if (lower.endsWith('.xlsx')) return _readXlsx(bytes);
  if (lower.endsWith('.xls')) {
    throw ImportReadException(LocaleProvider.instance.l10n.impOldXls);
  }
  return parseCsv(_decodeText(bytes));
}

String _decodeText(Uint8List bytes) {
  var b = bytes;
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    b = b.sublist(3);
  }
  try {
    return utf8.decode(b);
  } on FormatException {
    // Older Windows exports are often Windows-1252 / Latin-1.
    return latin1.decode(b);
  }
}

/// CSV with "," ";" or tab separators and quoted fields.
ImportTable parseCsv(String text) {
  final firstLine = text
      .split(RegExp(r'\r?\n'))
      .firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
  final counts = {
    ',': ','.allMatches(firstLine).length,
    ';': ';'.allMatches(firstLine).length,
    '\t': '\t'.allMatches(firstLine).length,
  };
  final sep = counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;

  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(c);
      }
    } else if (c == '"') {
      quoted = true;
    } else if (c == sep) {
      row.add(cell.toString().trim());
      cell.clear();
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      row.add(cell.toString().trim());
      cell.clear();
      rows.add(row);
      row = <String>[];
    } else {
      cell.write(c);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty) {
    row.add(cell.toString().trim());
    rows.add(row);
  }
  return rows.where((r) => r.any((c) => c.isNotEmpty)).toList();
}

ImportTable _readXlsx(Uint8List bytes) {
  final Excel excel;
  try {
    excel = Excel.decodeBytes(bytes);
  } catch (_) {
    throw ImportReadException(LocaleProvider.instance.l10n.impCantRead);
  }
  // The first sheet that has more than a header row.
  for (final sheet in excel.tables.values) {
    final rows = <List<String>>[];
    for (final r in sheet.rows) {
      rows.add([for (final c in r) _cellText(c?.value)]);
    }
    final filled = rows.where((r) => r.any((c) => c.isNotEmpty)).toList();
    if (filled.length > 1) return filled;
  }
  return const [];
}

String _cellText(CellValue? v) {
  if (v == null) return '';
  switch (v) {
    case IntCellValue():
      return '${v.value}';
    case DoubleCellValue():
      final d = v.value;
      // Whole numbers (ID and account numbers stored as numbers) without ".0"
      // or scientific notation.
      if (d == d.roundToDouble() && d.abs() < 1e16) {
        return d.toStringAsFixed(0);
      }
      return '$d';
    case DateCellValue():
      return _iso(v.year, v.month, v.day);
    case DateTimeCellValue():
      return _iso(v.year, v.month, v.day);
    case TextCellValue():
      return (v.value.text ?? '').trim();
    case FormulaCellValue():
      return v.formula.trim();
    default:
      return v.toString().trim();
  }
}

String _iso(int y, int m, int d) =>
    '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';

/// The row (within the first 15) that looks most like a header row, and the
/// columns it matches. Falls back to row 0 with nothing matched.
({int headerRow, Map<ImportField, int> mapping}) detectHeader(
    ImportTable table) {
  var bestRow = 0;
  var best = <ImportField, int>{};
  for (var r = 0; r < table.length && r < 15; r++) {
    final m = guessMapping(table[r]);
    if (m.length > best.length) {
      best = m;
      bestRow = r;
    }
  }
  if (best.length < 2)
    return (
      headerRow: 0,
      mapping: guessMapping(table.isEmpty ? const [] : table[0])
    );
  return (headerRow: bestRow, mapping: best);
}

/// Matches header cells to fields by name.
Map<ImportField, int> guessMapping(List<String> header) {
  final out = <ImportField, int>{};
  final used = <int>{};
  // Exact synonym matches first, in field order.
  for (final f in ImportField.values) {
    for (var c = 0; c < header.length; c++) {
      if (used.contains(c)) continue;
      if (importSynonyms[f]!.contains(normaliseHeader(header[c]))) {
        out[f] = c;
        used.add(c);
        break;
      }
    }
  }
  // "Name" + "Surname" columns: the "Name" column holds the first names.
  if (out.containsKey(ImportField.fullName) &&
      out.containsKey(ImportField.surname)) {
    final c = out.remove(ImportField.fullName)!;
    out.putIfAbsent(ImportField.firstName, () => c);
  }
  return out;
}

// ── Value parsing ─────────────────────────────────────────────────────────

/// "R 1 234,50", "28.79", "28,79", "1,234.50" → number.
double? parseAmount(String raw) {
  var s = raw.replaceAll(RegExp(r'[Rr\s ]'), '');
  if (s.isEmpty) return null;
  final lastComma = s.lastIndexOf(',');
  final lastDot = s.lastIndexOf('.');
  if (lastComma >= 0 && lastDot >= 0) {
    // The later one is the decimal mark.
    s = lastComma > lastDot
        ? s.replaceAll('.', '').replaceAll(',', '.')
        : s.replaceAll(',', '');
  } else if (lastComma >= 0) {
    s = s.replaceAll(',', '.');
  }
  return double.tryParse(s);
}

const _months = {
  'jan': 1,
  'feb': 2,
  'mar': 3,
  'apr': 4,
  'may': 5,
  'mei': 5,
  'jun': 6,
  'jul': 7,
  'aug': 8,
  'sep': 9,
  'oct': 10,
  'okt': 10,
  'nov': 11,
  'dec': 12,
  'des': 12,
};

/// Dates as payroll exports write them: 2024-03-01, 01/03/2024 (day first,
/// South African style), 1 Mar 2024, or an Excel serial number.
DateTime? parseImportDate(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  DateTime? valid(int y, int m, int d) {
    if (y < 100) y += y >= 50 ? 1900 : 2000;
    if (m < 1 || m > 12 || d < 1 || d > 31) return null;
    final dt = DateTime(y, m, d);
    return dt.month == m ? dt : null;
  }

  var m = RegExp(r'^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})').firstMatch(s);
  if (m != null) {
    return valid(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }
  m = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})$').firstMatch(s);
  if (m != null) {
    return valid(int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!));
  }
  m = RegExp(r'^(\d{1,2})[\s\-]+([A-Za-z]{3})[A-Za-z]*[\s\-,]+(\d{2,4})$')
      .firstMatch(s);
  if (m != null) {
    final mon = _months[m[2]!.toLowerCase()];
    if (mon == null) return null;
    return valid(int.parse(m[3]!), mon, int.parse(m[1]!));
  }
  // Excel serial day number (1900 date system).
  final serial = int.tryParse(s);
  if (serial != null && serial > 20000 && serial < 80000) {
    return DateTime(1899, 12, 30).add(Duration(days: serial));
  }
  return null;
}

EmploymentType? parseEmploymentType(String raw) {
  final s = normaliseHeader(raw);
  if (s.isEmpty) return null;
  const perm = [
    'permanent',
    'perm',
    'p',
    'fulltime',
    'ft',
    'permanente',
    'vas',
    'vaste'
  ];
  const seas = [
    'seasonal',
    'season',
    's',
    'temporary',
    'temp',
    'casual',
    'contract',
    'contractor',
    'parttime',
    'seisoen',
    'seisoenaal',
    'seisoenwerker',
    'tydelik',
    'los',
  ];
  if (perm.contains(s)) return EmploymentType.permanent;
  if (seas.contains(s)) return EmploymentType.seasonal;
  if (s.startsWith('perm') || s.startsWith('vas')) {
    return EmploymentType.permanent;
  }
  if (s.startsWith('seas') || s.startsWith('seis') || s.startsWith('temp')) {
    return EmploymentType.seasonal;
  }
  return null;
}

BankAccountType? parseAccountType(String raw) {
  final s = normaliseHeader(raw);
  if (s.isEmpty) return null;
  if (s == '1' ||
      s.startsWith('current') ||
      s.startsWith('cheque') ||
      s.startsWith('check') ||
      s.startsWith('tjek') ||
      s.startsWith('lopende')) {
    return BankAccountType.current;
  }
  if (s == '2' || s.startsWith('saving') || s.startsWith('spaar')) {
    return BankAccountType.savings;
  }
  if (s == '3' || s.startsWith('transmission') || s.startsWith('transmissie')) {
    return BankAccountType.transmission;
  }
  return null;
}

/// Bank name as typed in an export → the name the app uses ("First National
/// Bank" → "FNB"), or the text as given if it isn't a bank we know.
String normaliseBankName(String raw) {
  final s = normaliseHeader(raw);
  if (s.isEmpty) return '';
  const aliases = {
    'absa': 'ABSA', // l10n-ignore: bank names
    'fnb': 'FNB', // l10n-ignore: bank names
    'firstnational': 'FNB', // l10n-ignore: bank names
    'capitec': 'Capitec', // l10n-ignore: bank names
    'nedbank': 'Nedbank', // l10n-ignore: bank names
    'standard': 'Standard Bank', // l10n-ignore: bank names
    'sbsa': 'Standard Bank', // l10n-ignore: bank names
    'africanbank': 'African Bank', // l10n-ignore: bank names
    'discovery': 'Discovery Bank', // l10n-ignore: bank names
    'investec': 'Investec', // l10n-ignore: bank names
    'tyme': 'TymeBank', // l10n-ignore: bank names
  };
  for (final e in aliases.entries) {
    if (s.startsWith(e.key)) return e.value;
  }
  return raw.trim();
}

/// SA ID number check: 13 digits, a real birth date and the Luhn check digit.
bool isValidSaId(String id) {
  if (!RegExp(r'^\d{13}$').hasMatch(id)) return false;
  final mm = int.parse(id.substring(2, 4));
  final dd = int.parse(id.substring(4, 6));
  if (mm < 1 || mm > 12 || dd < 1 || dd > 31) return false;
  var sum = 0;
  for (var i = 0; i < 13; i++) {
    var d = int.parse(id[12 - i]);
    if (i.isOdd) {
      d *= 2;
      if (d > 9) d -= 9;
    }
    sum += d;
  }
  return sum % 10 == 0;
}

/// ID numbers lose their leading zero when a spreadsheet stores them as
/// numbers (people born 2000–2009): put it back.
String normaliseIdNumber(String raw) {
  final s = raw.replaceAll(RegExp(r'[\s\-]'), '');
  if (RegExp(r'^\d{12}$').hasMatch(s) && isValidSaId('0$s')) return '0$s';
  return s;
}

// ── Rows ──────────────────────────────────────────────────────────────────

enum ImportRowStatus { ready, warning, update, skipExisting, error }

class ImportRow {
  /// Line number in the file (1-based, as a spreadsheet shows it).
  final int line;
  final List<String> cells;
  final EmployeeModel? employee;
  final List<String> errors;
  final List<String> warnings;

  /// The existing employee this row matches (same ID number), if any.
  final EmployeeModel? existing;
  final bool updateExisting;

  ImportRow({
    required this.line,
    required this.cells,
    required this.employee,
    required this.errors,
    required this.warnings,
    this.existing,
    this.updateExisting = true,
  });

  ImportRowStatus get status {
    if (errors.isNotEmpty || employee == null) return ImportRowStatus.error;
    if (existing != null) {
      return updateExisting
          ? ImportRowStatus.update
          : ImportRowStatus.skipExisting;
    }
    return warnings.isEmpty ? ImportRowStatus.ready : ImportRowStatus.warning;
  }

  bool get willSave =>
      status == ImportRowStatus.ready ||
      status == ImportRowStatus.warning ||
      status == ImportRowStatus.update;

  String get displayName => employee?.name ?? '';
}

/// Turns the data rows (below [headerRow]) into checked import rows.
List<ImportRow> buildImportRows({
  required ImportTable table,
  required int headerRow,
  required Map<ImportField, int> mapping,
  required String companyId,
  required List<EmployeeModel> existing,
  double? defaultRate,
  bool updateExisting = true,
  DateTime? now,
}) {
  final l = LocaleProvider.instance.l10n;
  final today = now ?? DateTime.now();
  final byId = <String, EmployeeModel>{
    for (final e in existing)
      if (e.idNumber.trim().isNotEmpty) normaliseIdNumber(e.idNumber): e,
  };
  final seenIds = <String, int>{};
  final out = <ImportRow>[];

  for (var r = headerRow + 1; r < table.length; r++) {
    final cells = table[r];
    String cell(ImportField f) {
      final c = mapping[f];
      if (c == null || c >= cells.length) return '';
      return cells[c].trim();
    }

    if (mapping.values
        .every((c) => c >= cells.length || cells[c].trim().isEmpty)) {
      continue; // blank row
    }
    final errors = <String>[];
    final warnings = <String>[];

    // Name
    final surname = cell(ImportField.surname);
    var name = cell(ImportField.fullName);
    if (name.isEmpty) {
      name = [cell(ImportField.firstName), surname]
          .where((s) => s.isNotEmpty)
          .join(' ');
    } else if (surname.isNotEmpty &&
        !name.toLowerCase().contains(surname.toLowerCase())) {
      name = '$name $surname';
    }
    name = name.replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty) errors.add(l.impErrNoName);

    // ID number
    final id = normaliseIdNumber(cell(ImportField.idNumber));
    if (id.isEmpty) {
      errors.add(l.impErrNoId);
    } else if (RegExp(r'^\d{13}$').hasMatch(id)) {
      if (!isValidSaId(id)) warnings.add(l.impWarnIdCheck);
    } else if (RegExp(r'^\d+$').hasMatch(id)) {
      warnings.add(l.impWarnIdLength(id.length));
    }
    if (id.isNotEmpty) {
      final first = seenIds[id];
      if (first != null) {
        errors.add(l.impErrDuplicateId(first));
      } else {
        seenIds[id] = r + 1;
      }
    }

    // Hourly rate
    final rateRaw = cell(ImportField.hourlyRate);
    double? rate;
    if (rateRaw.isEmpty) {
      rate = defaultRate;
      if (rate == null) errors.add(l.impErrNoRate);
    } else {
      rate = parseAmount(rateRaw);
      if (rate == null) {
        errors.add(l.impErrBadRate(rateRaw));
      } else if (rate <= 0) {
        errors.add(l.impErrZeroRate);
      } else if (rate > 1000) {
        warnings.add(l.impWarnHighRate);
      }
    }

    // Employment type
    final typeRaw = cell(ImportField.employmentType);
    var type = parseEmploymentType(typeRaw);
    if (type == null && typeRaw.isNotEmpty) {
      warnings.add(l.impWarnType(typeRaw));
    }

    // Start date
    final dateRaw = cell(ImportField.startDate);
    var start = parseImportDate(dateRaw);
    if (start == null && dateRaw.isNotEmpty) {
      warnings.add(l.impWarnDate(dateRaw));
    } else if (start != null && start.isAfter(today)) {
      warnings.add(l.impWarnFutureDate(dateRaw));
      start = null;
    }

    // Banking (all optional)
    final bank = normaliseBankName(cell(ImportField.bankName));
    final account =
        cell(ImportField.accountNumber).replaceAll(RegExp(r'[\s\-]'), '');
    var branch = cell(ImportField.branchCode).replaceAll(RegExp(r'[\s\-]'), '');
    if (RegExp(r'^\d{4,5}$').hasMatch(branch)) {
      branch = branch.padLeft(6, '0'); // leading zero lost in a spreadsheet
    }
    if (branch.isEmpty && account.isNotEmpty) {
      branch = kSaUniversalBranchCodes[bank] ?? '';
    }
    if (account.isNotEmpty && !RegExp(r'^\d{6,16}$').hasMatch(account)) {
      warnings.add(l.impWarnAccount);
    }
    if (branch.isNotEmpty && !RegExp(r'^\d{6}$').hasMatch(branch)) {
      warnings.add(l.impWarnBranch);
    }
    if (account.isNotEmpty && branch.isEmpty) warnings.add(l.impWarnNoBranch);
    final accTypeRaw = cell(ImportField.accountType);
    final accType = parseAccountType(accTypeRaw);
    if (accType == null && accTypeRaw.isNotEmpty) {
      warnings.add(l.impWarnAccountType(accTypeRaw));
    }

    final match = id.isEmpty ? null : byId[id];
    EmployeeModel? employee;
    if (errors.isEmpty) {
      final job = cell(ImportField.jobDescription);
      final holder = cell(ImportField.accountHolder);
      if (match != null) {
        // Update: only overwrite what the file actually has.
        employee = match.copyWith(
          name: name,
          idNumber: id,
          normalHourlyRate: rateRaw.isEmpty ? match.normalHourlyRate : rate,
          employmentStartDate: start,
          employmentType: type,
          jobDescription: job.isEmpty ? null : job,
          bankName: bank.isEmpty ? null : bank,
          accountHolderName: holder.isEmpty ? null : holder,
          accountNumber: account.isEmpty ? null : account,
          branchCode: branch.isEmpty ? null : branch,
          accountType: accType,
        );
      } else {
        employee = EmployeeModel(
          id: '',
          companyId: companyId,
          name: name,
          idNumber: id,
          normalHourlyRate: rate!,
          employmentStartDate: start,
          employmentType: type ?? EmploymentType.permanent,
          jobDescription: job,
          bankName: bank,
          accountHolderName: holder,
          accountNumber: account,
          branchCode: branch,
          accountType: accType ?? BankAccountType.savings,
          createdAt: today,
          updatedAt: today,
        );
      }
    }

    out.add(ImportRow(
      line: r + 1,
      cells: cells,
      employee: employee,
      errors: errors,
      warnings: warnings,
      existing: match,
      updateExisting: updateExisting,
    ));
  }
  return out;
}

/// The rows that won't be saved, as a CSV with a "Problem" column, so they can
/// be fixed in the spreadsheet and imported again.
String rowsToFixCsv(List<String> header, List<ImportRow> rows) {
  String q(String s) =>
      RegExp(r'[",;\n\r]').hasMatch(s) ? '"${s.replaceAll('"', '""')}"' : s;
  final b = StringBuffer()
    ..writeln([...header, LocaleProvider.instance.l10n.impProblemColumn]
        .map(q)
        .join(','));
  for (final r in rows) {
    final cells = [...r.cells];
    while (cells.length < header.length) {
      cells.add('');
    }
    b.writeln([...cells, r.errors.join('; ')].map(q).join(','));
  }
  return b.toString();
}

// Example values for the template's help sheet.
const _exampleName = 'Johannes Mokoena'; // l10n-ignore: example data
const _exampleId = '8001015009087'; // l10n-ignore: example data
const _exampleRate = '30.23';
const _exampleDate = '2024-03-01';
const _exampleBank = 'Capitec'; // l10n-ignore: example data
const _exampleAccount = '1234567890';
const _exampleBranch = '470010';

/// A blank template with the column names the import recognises, plus a
/// sheet explaining each column with an example.
Uint8List buildImportTemplate() {
  final l = LocaleProvider.instance.l10n;
  final excel = Excel.createExcel();
  final defaultName = excel.getDefaultSheet();
  final sheet = excel[l.impTemplateSheet];
  final headers = [
    l.impFieldFullName,
    l.impFieldIdNumber,
    l.impFieldRate,
    l.impFieldJob,
    l.impFieldType,
    l.impFieldStartDate,
    l.impFieldBank,
    l.impFieldHolder,
    l.impFieldAccountNo,
    l.impFieldBranch,
    l.impFieldAccountType,
  ];
  sheet.appendRow([for (final h in headers) TextCellValue(h)]);

  final help = excel[l.impTemplateHelpSheet];
  help.appendRow([
    TextCellValue(l.impTemplateColColumn),
    TextCellValue(l.impTemplateColExample),
    TextCellValue(l.impTemplateColNotes),
  ]);
  final examples = [
    (l.impFieldFullName, _exampleName, l.impHelpName),
    (l.impFieldIdNumber, _exampleId, l.impHelpId),
    (l.impFieldRate, _exampleRate, l.impHelpRate),
    (l.impFieldJob, l.impExampleJob, l.impHelpOptional),
    (l.impFieldType, l.employmentPermanent, l.impHelpType),
    (l.impFieldStartDate, _exampleDate, l.impHelpDate),
    (l.impFieldBank, _exampleBank, l.impHelpBank),
    (l.impFieldHolder, '', l.impHelpHolder),
    (l.impFieldAccountNo, _exampleAccount, l.impHelpOptional),
    (l.impFieldBranch, _exampleBranch, l.impHelpBranch),
    (l.impFieldAccountType, l.accountSavings, l.impHelpAccountType),
  ];
  for (final e in examples) {
    help.appendRow(
        [TextCellValue(e.$1), TextCellValue(e.$2), TextCellValue(e.$3)]);
  }
  if (defaultName != null && defaultName != l.impTemplateSheet) {
    excel.delete(defaultName);
  }
  excel.setDefaultSheet(l.impTemplateSheet);
  return Uint8List.fromList(excel.encode()!);
}
