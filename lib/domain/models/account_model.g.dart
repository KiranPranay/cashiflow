// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'account_model.dart';

// **************************************************************************
// TypeAdapterGenerator
// **************************************************************************

class AccountModelAdapter extends TypeAdapter<AccountModel> {
  @override
  final int typeId = 1;

  @override
  AccountModel read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    return AccountModel(
      id: fields[0] as String,
      name: fields[1] as String,
      type: fields[2] as String,
      balance: fields[3] as double,
      openingBalance: fields[7] == null ? 0.0 : fields[7] as double,
      openingBalanceDate: fields[8] as DateTime?,
      creditLimit: fields[4] as double,
      limitGroup: fields[9] as String?,
      statementDay: fields[10] as int?,
      heldBy: fields[11] as String?,
      dueDay: fields[12] as int?,
      colorHex: fields[5] as int,
      iconName: fields[6] as String,
    );
  }

  @override
  void write(BinaryWriter writer, AccountModel obj) {
    writer
      ..writeByte(13)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.name)
      ..writeByte(2)
      ..write(obj.type)
      ..writeByte(3)
      ..write(obj.balance)
      ..writeByte(4)
      ..write(obj.creditLimit)
      ..writeByte(5)
      ..write(obj.colorHex)
      ..writeByte(6)
      ..write(obj.iconName)
      ..writeByte(7)
      ..write(obj.openingBalance)
      ..writeByte(8)
      ..write(obj.openingBalanceDate)
      ..writeByte(9)
      ..write(obj.limitGroup)
      ..writeByte(10)
      ..write(obj.statementDay)
      ..writeByte(11)
      ..write(obj.heldBy)
      ..writeByte(12)
      ..write(obj.dueDay);
  }

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AccountModelAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
