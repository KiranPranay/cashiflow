// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'loan_model.dart';

// **************************************************************************
// TypeAdapterGenerator
// **************************************************************************

class LoanModelAdapter extends TypeAdapter<LoanModel> {
  @override
  final int typeId = 4;

  @override
  LoanModel read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    return LoanModel(
      id: fields[0] as String,
      name: fields[1] as String,
      lender: fields[2] as String,
      principal: fields[3] as double,
      annualInterestRate: fields[4] as double,
      startDate: fields[7] as DateTime,
      emiAmount: fields[5] == null ? 0.0 : fields[5] as double,
      tenureMonths: fields[6] == null ? 0 : fields[6] as int,
      accountId: fields[8] as String?,
      outstandingOverride: fields[9] as double?,
      outstandingAsOf: fields[10] as DateTime?,
      closed: fields[11] == null ? false : fields[11] as bool,
      notes: fields[12] as String?,
    );
  }

  @override
  void write(BinaryWriter writer, LoanModel obj) {
    writer
      ..writeByte(13)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.name)
      ..writeByte(2)
      ..write(obj.lender)
      ..writeByte(3)
      ..write(obj.principal)
      ..writeByte(4)
      ..write(obj.annualInterestRate)
      ..writeByte(5)
      ..write(obj.emiAmount)
      ..writeByte(6)
      ..write(obj.tenureMonths)
      ..writeByte(7)
      ..write(obj.startDate)
      ..writeByte(8)
      ..write(obj.accountId)
      ..writeByte(9)
      ..write(obj.outstandingOverride)
      ..writeByte(10)
      ..write(obj.outstandingAsOf)
      ..writeByte(11)
      ..write(obj.closed)
      ..writeByte(12)
      ..write(obj.notes);
  }

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LoanModelAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
