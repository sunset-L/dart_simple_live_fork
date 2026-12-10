import 'dart:convert';

T? asT<T>(dynamic value) {
  if (value is T) {
    return value;
  }
  return null;
}

class SyncClientInfoModel {
  SyncClientInfoModel({
    required this.name,
    required this.version,
    required this.address,
    required this.port,
    required this.type,
    this.supportsDouyinAccount = false,
    this.supportsKuaishouAccount = false,
  });

  factory SyncClientInfoModel.fromJson(Map<String, dynamic> json) =>
      SyncClientInfoModel(
        type: asT<String>(json['type'])!,
        supportsDouyinAccount: json['supportsDouyinAccount'] == true,
        supportsKuaishouAccount: json['supportsKuaishouAccount'] == true,
        name: asT<String>(json['name'])!,
        version: asT<String>(json['version'])!,
        address: asT<String>(json['address'])!,
        port: asT<int>(json['port'])!,
      );
  final bool supportsDouyinAccount;
  final bool supportsKuaishouAccount;
  String type;
  String name;
  String version;
  String address;
  int port;

  @override
  String toString() {
    return jsonEncode(this);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'supportsDouyinAccount': supportsDouyinAccount,
        'supportsKuaishouAccount': supportsKuaishouAccount,
        'name': name,
        'version': version,
        'address': address,
        'port': port,
        'type': type,
      };
}
