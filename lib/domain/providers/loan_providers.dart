import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'package:cashi_flow/data/repositories/hive_loan_repository.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/repositories/loan_repository.dart';

// Typed to the interface so a screen can be driven by a stand-in in a test
// without opening a box.
final loanRepositoryProvider = Provider<LoanRepository>((ref) {
  return HiveLoanRepository(Hive.box<LoanModel>('loans'));
});

final loansStreamProvider = StreamProvider<List<LoanModel>>((ref) {
  return ref.watch(loanRepositoryProvider).watchLoans();
});
