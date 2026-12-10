import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/data/repositories/hive_transaction_repository.dart';
import 'package:cashi_flow/domain/repositories/transaction_repository.dart';

// Typed to the interface, not to the Hive implementation, so a screen can be
// driven by a stand-in ledger in a test without opening a box.
final transactionRepositoryProvider = Provider<TransactionRepository>((ref) {
  final box = Hive.box<TransactionModel>('transactions_v2');
  return HiveTransactionRepository(box);
});

final transactionsStreamProvider = StreamProvider<List<TransactionModel>>((ref) {
  final repo = ref.watch(transactionRepositoryProvider);
  return repo.watchTransactions();
});
