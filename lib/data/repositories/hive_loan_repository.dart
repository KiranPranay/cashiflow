import 'package:hive_flutter/hive_flutter.dart';

import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/repositories/loan_repository.dart';

class HiveLoanRepository implements LoanRepository {
  HiveLoanRepository(this._box);

  final Box<LoanModel> _box;

  @override
  Stream<List<LoanModel>> watchLoans() async* {
    yield _box.values.toList();
    yield* _box.watch().map((_) => _box.values.toList());
  }

  @override
  Future<List<LoanModel>> getAllLoans() async => _box.values.toList();

  @override
  Future<void> addLoan(LoanModel loan) => _box.put(loan.id, loan);

  @override
  Future<void> updateLoan(LoanModel loan) => _box.put(loan.id, loan);

  @override
  Future<void> deleteLoan(String id) => _box.delete(id);
}
