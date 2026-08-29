import 'package:flutter_test/flutter_test.dart';
import 'package:cashi_flow/core/money.dart';

void main() {
  test('groups digits the Indian way', () {
    expect(groupIndian('1'), '1');
    expect(groupIndian('123'), '123');
    expect(groupIndian('1234'), '1,234');
    expect(groupIndian('12345'), '12,345');
    expect(groupIndian('123456'), '1,23,456');
    expect(groupIndian('1234567'), '12,34,567');
    expect(groupIndian('12345678'), '1,23,45,678');
  });

  test('formats money with sign outside the symbol', () {
    expect(formatMoney(1234.5), '₹1,234.50');
    expect(formatMoney(-1234.5), '-₹1,234.50');
    expect(formatMoney(1000000), '₹10,00,000.00');
    expect(formatMoney(978.15, withPaise: false), '₹978');
    expect(formatMoney(50, signed: true), '+₹50.00');
    expect(formatMoney(-50, signed: true), '-₹50.00');
    expect(formatMoney(0), '₹0.00');
  });

  test('formats dates', () {
    expect(formatDay(DateTime(2026, 8, 29)), '29 Aug 2026');
    expect(formatMonth(DateTime(2026, 8, 29)), 'August 2026');
    expect(formatTime(DateTime(2026, 8, 29, 15, 45)), '3:45 PM');
    expect(formatTime(DateTime(2026, 8, 29, 0, 5)), '12:05 AM');
    expect(formatTime(DateTime(2026, 8, 29, 12, 0)), '12:00 PM');
  });
}
