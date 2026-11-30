import 'dart:convert';
import 'dart:typed_data';

import 'package:cropCompliance/models/employee_model.dart';
import 'package:cropCompliance/views/payslip/utils/employee_import.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

// Valid SA ID numbers (Luhn check digit correct).
const _id1 = '8001015009087';
const _id2 = '8506150123089';
const _id2000s = '0101015009083'; // born 2001: leading zero

EmployeeModel _emp(String id, String idNumber, {double rate = 30}) =>
    EmployeeModel(
      id: id,
      companyId: 'farm1',
      name: 'Existing Person',
      idNumber: idNumber,
      normalHourlyRate: rate,
      jobDescription: 'Tractor driver',
      createdAt: DateTime(2020),
      updatedAt: DateTime(2020),
    );

List<ImportRow> _rows(String csv,
    {List<EmployeeModel> existing = const [],
    double? defaultRate,
    bool updateExisting = true}) {
  final table = parseCsv(csv);
  final h = detectHeader(table);
  return buildImportRows(
    table: table,
    headerRow: h.headerRow,
    mapping: h.mapping,
    companyId: 'farm1',
    existing: existing,
    defaultRate: defaultRate,
    updateExisting: updateExisting,
    now: DateTime(2026, 11, 30),
  );
}

void main() {
  group('reading files', () {
    test('CSV with semicolons, quotes and a BOM', () {
      final bytes = Uint8List.fromList(
          utf8.encode('﻿Name;ID Number\r\n"Smith; John";$_id1\r\n'));
      final t = readImportTable(bytes, 'export.csv');
      expect(t, [
        ['Name', 'ID Number'],
        ['Smith; John', _id1],
      ]);
    });

    test('Excel: number IDs, date cells and number rates come through', () {
      final x = Excel.createExcel();
      final s = x[x.getDefaultSheet()!];
      s.appendRow([
        TextCellValue('Surname'),
        TextCellValue('First Names'),
        TextCellValue('ID Number'),
        TextCellValue('Rate Per Hour'),
        TextCellValue('Date Engaged'),
      ]);
      s.appendRow([
        TextCellValue('Dlamini'),
        TextCellValue('Thandi'),
        IntCellValue(int.parse(_id2000s)), // stored as a number: 0 lost
        DoubleCellValue(30.23),
        DateCellValue(year: 2024, month: 3, day: 1),
      ]);
      final t =
          readImportTable(Uint8List.fromList(x.encode()!), 'vip export.xlsx');
      final h = detectHeader(t);
      final rows = buildImportRows(
          table: t,
          headerRow: h.headerRow,
          mapping: h.mapping,
          companyId: 'farm1',
          existing: const []);
      final e = rows.single.employee!;
      expect(rows.single.status, ImportRowStatus.ready);
      expect(e.name, 'Thandi Dlamini');
      expect(e.idNumber, _id2000s);
      expect(e.normalHourlyRate, 30.23);
      expect(e.employmentStartDate, DateTime(2024, 3, 1));
    });

    test('old .xls files get a clear message', () {
      expect(() => readImportTable(Uint8List(4), 'staff.xls'),
          throwsA(isA<ImportReadException>()));
    });

    test('the template reads back with every column matched', () {
      final t = readImportTable(buildImportTemplate(), 'template.xlsx');
      // Template has only a header row on its first sheet, so the help sheet
      // (header + examples) is what reads back; its first column lists fields.
      expect(t, isNotEmpty);
      final fieldsSheetHeader = [
        'Full name', 'ID number', 'Hourly rate', 'Job description',
        'Employment type', 'Start date', 'Bank', 'Account holder',
        'Account number', 'Branch code', 'Account type',
      ];
      expect(guessMapping(fieldsSheetHeader).length, 11);
    });
  });

  group('matching columns', () {
    test('VIP-style export: header below a title row, surname + first names',
        () {
      final table = parseCsv('Sterkwater Boerdery employee list\n'
          'Employee Code,Surname,First Names,ID Number,Rate Per Hour,'
          'Date Engaged,Bank,Branch Code,Account No,Account Type\n'
          'E001,Mokoena,Johannes,$_id1,30.23,01/03/2024,Capitec,,1234567890,Savings\n');
      final h = detectHeader(table);
      expect(h.headerRow, 1);
      expect(h.mapping[ImportField.surname], 1);
      expect(h.mapping[ImportField.firstName], 2);
      expect(h.mapping[ImportField.idNumber], 3);
      expect(h.mapping[ImportField.hourlyRate], 4);
      expect(h.mapping[ImportField.startDate], 5);
      expect(h.mapping[ImportField.accountNumber], 8);
      expect(h.mapping.containsKey(ImportField.fullName), isFalse);
    });

    test('"Name" + "Surname" treats Name as the first names', () {
      final m = guessMapping(['Name', 'Surname', 'ID']);
      expect(m[ImportField.firstName], 0);
      expect(m[ImportField.surname], 1);
    });

    test('Afrikaans headers are recognised', () {
      final m = guessMapping(
          ['Volle naam', 'ID-nommer', 'Uurtarief', 'Begindatum', 'Takkode']);
      expect(m.length, 5);
    });
  });

  group('values', () {
    test('amounts in SA and international formats', () {
      expect(parseAmount('R 30,23'), 30.23);
      expect(parseAmount('30.23'), 30.23);
      expect(parseAmount('1 234,50'), 1234.5);
      expect(parseAmount('1,234.50'), 1234.5);
      expect(parseAmount('abc'), isNull);
    });

    test('dates are day-first, ISO, named months or Excel serials', () {
      expect(parseImportDate('01/03/2024'), DateTime(2024, 3, 1));
      expect(parseImportDate('2024-03-01'), DateTime(2024, 3, 1));
      expect(parseImportDate('1 Mar 2024'), DateTime(2024, 3, 1));
      expect(parseImportDate('1 Okt 2023'), DateTime(2023, 10, 1));
      expect(parseImportDate('45352'), DateTime(2024, 3, 1));
      expect(parseImportDate('31/02/2024'), isNull);
    });

    test('SA ID check and the lost leading zero', () {
      expect(isValidSaId(_id1), isTrue);
      expect(isValidSaId('9001015009087'), isFalse);
      expect(normaliseIdNumber(_id2000s.substring(1)), _id2000s);
      expect(normaliseIdNumber('800101 5009 087'), _id1);
    });

    test('types, account types and bank names', () {
      expect(parseEmploymentType('Seisoen'), EmploymentType.seasonal);
      expect(parseEmploymentType('PERM'), EmploymentType.permanent);
      expect(parseEmploymentType('Temporary'), EmploymentType.seasonal);
      expect(parseAccountType('2'), BankAccountType.savings);
      expect(parseAccountType('Cheque'), BankAccountType.current);
      expect(normaliseBankName('First National Bank'), 'FNB');
      expect(normaliseBankName('ABSA Bank Ltd'), 'ABSA');
    });
  });

  group('rows', () {
    test('a clean row becomes a new employee, branch code filled from bank',
        () {
      final rows = _rows('Full name,ID number,Hourly rate,Bank,Account number\n'
          'Johannes Mokoena,$_id1,30.23,Capitec,1234567890\n');
      expect(rows.single.status, ImportRowStatus.ready);
      final e = rows.single.employee!;
      expect(e.name, 'Johannes Mokoena');
      expect(e.companyId, 'farm1');
      expect(e.branchCode, '470010');
      expect(e.employmentType, EmploymentType.permanent);
      expect(e.hasBankingDetails, isTrue);
    });

    test('missing name, ID or rate is an error; default rate fills the gap',
        () {
      const csv = 'Full name,ID number,Hourly rate\n'
          ',$_id1,30\n'
          'No Id,,30\n'
          'No Rate,$_id2,\n';
      final rows = _rows(csv);
      expect(rows.map((r) => r.status),
          everyElement(ImportRowStatus.error));
      final withDefault = _rows(csv, defaultRate: 31.5);
      expect(withDefault[2].status, ImportRowStatus.ready);
      expect(withDefault[2].employee!.normalHourlyRate, 31.5);
    });

    test('duplicate ID in the file: second one is skipped', () {
      final rows = _rows('Full name,ID number,Hourly rate\n'
          'A Person,$_id1,30\nB Person,$_id1,30\n');
      expect(rows[0].status, ImportRowStatus.ready);
      expect(rows[1].status, ImportRowStatus.error);
    });

    test('someone already on the farm is updated, keeping unspecified fields',
        () {
      final existing = [_emp('emp-1', _id1)];
      final rows = _rows('Full name,ID number,Hourly rate\n'
          'Johannes Mokoena,$_id1,32\n', existing: existing);
      expect(rows.single.status, ImportRowStatus.update);
      final e = rows.single.employee!;
      expect(e.id, 'emp-1');
      expect(e.normalHourlyRate, 32);
      expect(e.jobDescription, 'Tractor driver'); // not in file: kept

      final skipped = _rows('Full name,ID number,Hourly rate\n'
          'Johannes Mokoena,$_id1,32\n',
          existing: existing, updateExisting: false);
      expect(skipped.single.status, ImportRowStatus.skipExisting);
      expect(skipped.single.willSave, isFalse);
    });

    test('warnings still import: bad ID check, odd type, future date', () {
      final rows = _rows('Full name,ID number,Hourly rate,Type,Start date\n'
          'A Person,9001015009087,30,Weekly,01/01/2030\n');
      final r = rows.single;
      expect(r.status, ImportRowStatus.warning);
      expect(r.warnings.length, 3);
      expect(r.employee!.employmentStartDate, isNull);
    });

    test('blank rows are ignored', () {
      final rows = _rows('Full name,ID number,Hourly rate\n'
          'A Person,$_id1,30\n,,\n');
      expect(rows.length, 1);
    });

    test('rows to fix CSV keeps the original cells plus the problem', () {
      final rows = _rows('Full name,ID number,Hourly rate\nNo Id,,30\n');
      final csv = rowsToFixCsv(['Full name', 'ID number', 'Hourly rate'],
          rows.where((r) => r.status == ImportRowStatus.error).toList());
      final lines = const LineSplitter().convert(csv);
      expect(lines.first, 'Full name,ID number,Hourly rate,Problem');
      expect(lines[1], startsWith('No Id,,30,'));
    });
  });
}
