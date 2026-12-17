import 'package:cashi_flow/domain/models/loan_model.dart';

abstract class LoanRepository {
  Stream<List<LoanModel>> watchLoans();
  Future<List<LoanModel>> getAllLoans();
  Future<void> addLoan(LoanModel loan);
  Future<void> updateLoan(LoanModel loan);
  Future<void> deleteLoan(String id);
}
