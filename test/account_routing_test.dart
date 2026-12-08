import 'package:flutter_test/flutter_test.dart';
import 'package:cashi_flow/domain/account_routing.dart';
import 'package:cashi_flow/domain/models/account_model.dart';

AccountModel _acc(String id, String name, String type) =>
    AccountModel(id: id, name: name, type: type, balance: 0);

void main() {
  // The real shape of the problem: two accounts at the same bank, whose names
  // share their only distinguishing token.
  final accounts = [
    _acc('kotak_bank', 'Kotak Mahindra Bank', 'Bank'),
    _acc('kotak_card', 'Kotak Credit Card', 'Credit'),
    _acc('axis_bank', 'Axis Bank', 'Bank'),
    _acc('axis_card', 'Axis Credit Card', 'Credit'),
    _acc('amazon', 'Amazon Wallet', 'Wallet'),
  ];

  String? routed(String text) => resolveAccountFor(text, accounts)?.id;

  group('instrument kind', () {
    test('reads a credit card as a card', () {
      expect(instrumentKindIn('spent on your Kotak Credit Card x8640'),
          InstrumentKind.creditCard);
      expect(instrumentKindIn('using Axis Bank Credit Card no. XX4644'),
          InstrumentKind.creditCard);
    });

    test('reads a debit card as the bank account it draws on', () {
      expect(
          instrumentKindIn('Rs.948.00 spent via Kotak Debit Card XX0000 at SWIGGY'),
          InstrumentKind.bankAccount);
    });

    test('reads an account number as a bank account', () {
      expect(instrumentKindIn('Sent Rs.70.00 from Kotak Bank A/c X9198'),
          InstrumentKind.bankAccount);
    });

    test('ignores a card named only as the payee', () {
      // The money left the bank account; the card is who got paid.
      expect(
          instrumentKindIn(
              'Rs.5,000 debited from your A/c XX9198 towards AXIS BANK CREDIT CARD'),
          InstrumentKind.bankAccount);
    });

    test('falls back to the payee clause when the subject names nothing', () {
      // An incoming card payment puts the whole instrument after "towards".
      expect(
          instrumentKindIn(
              'Payment of INR 500.00 has been received towards your Axis Bank '
              'Credit Card XX4644'),
          InstrumentKind.creditCard);
    });
  });

  group('routing', () {
    test('files a card spend against the card, not the bank', () {
      // Both Kotak accounts score equally on the name alone, so this used to
      // land on whichever was stored first — 53 rows misfiled in one cycle.
      expect(
          routed('Transaction successful on your Kotak Credit Card x8640 at '
              'BLINKIT for Rs.349.00'),
          'kotak_card');
      expect(
          routed('Rs.1,299.00 spent using Axis Bank Credit Card no. XX4644 at '
              'AMAZON'),
          'axis_card');
    });

    test('files a bank spend against the bank, not the card', () {
      expect(
          routed('Sent Rs.66.43 from Kotak Bank A/c X9198 to K459 KFC MOOSAPET'),
          'kotak_bank');
      expect(
          routed('INR 1,250.00 has been debited from your Axis Bank A/c XX0000 '
              'towards SWIGGY'),
          'axis_bank');
    });

    test('a card bill paid from a bank account belongs to the bank', () {
      // The money left the account; the card is the payee.
      expect(
          routed('Rs.5,000.00 debited from your Kotak Bank A/c XX9198 towards '
              'AXIS BANK CREDIT CARD'),
          'kotak_bank');
    });

    test('a payment arriving on a card belongs to the card', () {
      expect(
          routed('Payment of INR 500.00 has been received towards your Axis '
              'Bank Credit Card XX4644'),
          'axis_card');
    });

    test('routes a wallet top-up to the wallet', () {
      expect(routed('Rs 200.00 added to Amazon Wallet. Updated Balance: 663.84'),
          'amazon');
    });

    test('names nothing the user holds, so routes nowhere', () {
      expect(routed('Rs.500 debited from your HDFC Bank A/c XX1234'), isNull);
      // The instrument alone must never promote an account the text does not
      // name, or every unrecognised card alert would land on a random card.
      expect(routed('Rs.500 spent on your Credit Card XX1234'), isNull);
    });
  });

  group('own card payments', () {
    test('spots a rotation from either side', () {
      expect(
          looksLikeOwnCardPayment(
              'Payment of INR 500.00 has been received towards your Axis Bank '
              'Credit Card XX4644',
              accounts),
          isTrue);
      expect(
          looksLikeOwnCardPayment(
              'Rs.5,000.00 debited from your Kotak Bank A/c XX9198 towards '
              'AXIS BANK CREDIT CARD',
              accounts),
          isTrue);
      expect(
          looksLikeOwnCardPayment(
              'Your Kotak Credit Card bill payment of Rs.8,000.00 is successful',
              accounts),
          isTrue);
    });

    test('an ordinary payment to a person is not a rotation', () {
      expect(
          looksLikeOwnCardPayment(
              'Payment of Rs.500.00 received towards your Axis Bank A/c XX0000',
              accounts),
          isFalse);
      expect(
          looksLikeOwnCardPayment(
              'Sent Rs.66.43 from Kotak Bank A/c X9198 to K459 KFC', accounts),
          isFalse);
    });

    test('settling somebody else s card is a real expense', () {
      expect(
          looksLikeOwnCardPayment(
              'Rs.3,000.00 paid towards HDFC Bank Credit Card XX7788', accounts),
          isFalse);
    });

    test('a card spend is not a rotation', () {
      expect(
          looksLikeOwnCardPayment(
              'Transaction successful on your Kotak Credit Card x8640 at BLINKIT',
              accounts),
          isFalse);
    });
  });
}
