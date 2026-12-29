// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'chat_message_model.dart';

// **************************************************************************
// TypeAdapterGenerator
// **************************************************************************

class ChatMessageModelAdapter extends TypeAdapter<ChatMessageModel> {
  @override
  final int typeId = 5;

  @override
  ChatMessageModel read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    return ChatMessageModel(
      id: fields[0] as String,
      threadId: fields[1] as String,
      role: fields[2] as String,
      text: fields[3] as String,
      at: fields[4] as DateTime,
      vector: (fields[5] as List).cast<double>(),
      groundedOn: fields[6] as String?,
      incomplete: fields[7] == null ? false : fields[7] as bool,
    );
  }

  @override
  void write(BinaryWriter writer, ChatMessageModel obj) {
    writer
      ..writeByte(8)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.threadId)
      ..writeByte(2)
      ..write(obj.role)
      ..writeByte(3)
      ..write(obj.text)
      ..writeByte(4)
      ..write(obj.at)
      ..writeByte(5)
      ..write(obj.vector)
      ..writeByte(6)
      ..write(obj.groundedOn)
      ..writeByte(7)
      ..write(obj.incomplete);
  }

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatMessageModelAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
