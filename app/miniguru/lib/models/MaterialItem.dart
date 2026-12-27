// lib/models/MaterialItem.dart
// Represents a STEM material a child can pick for their project
// Named MaterialItem to avoid conflict with Flutter's Material widget
//
// CHANGE from original: added json['goinsPrice'] to fromJson fallback chain
// Everything else is identical to the existing file.

import 'dart:convert';

class MaterialItem {
  final String id;
  final String name;
  final String categoryId;
  final String categoryName;
  final int goinsPerUnit;    // Goins deducted per unit picked
  final String unit;         // "piece", "gram", "ml", "cm", "sheet", etc.
  final String? imageUrl;
  final String? amazonUrl;
  final String? icon;
  final bool isAvailable;
  final String? variantOf;   // id of the main item when this is a variant

  const MaterialItem({
    required this.id,
    required this.name,
    required this.categoryId,
    required this.categoryName,
    required this.goinsPerUnit,
    required this.unit,
    this.imageUrl,
    this.amazonUrl,
    this.icon,
    this.isAvailable = true,
    this.variantOf,
  });

  // A material the child typed themselves. Name and Goins travel inside the id,
  // so drafts and uploads carry it without any other change.
  factory MaterialItem.custom(String name, int goins) => MaterialItem(
        id: 'custom_${goins}_${base64Url.encode(utf8.encode(name))}',
        name: name,
        categoryId: 'custom',
        categoryName: 'My own',
        goinsPerUnit: goins,
        unit: 'piece',
        icon: '✏️',
      );

  static MaterialItem? fromCustomId(String id) {
    final m = RegExp(r'^custom_(\d+)_(.+)$').firstMatch(id);
    if (m == null) return null;
    try {
      return MaterialItem.custom(utf8.decode(base64Url.decode(m.group(2)!)), int.parse(m.group(1)!));
    } catch (_) {
      return null;
    }
  }

  bool get isCustom => id.startsWith('custom_');

  factory MaterialItem.fromJson(Map<String, dynamic> json) {
    return MaterialItem(
      id: json['id']?.toString() ?? '',
      name: json['name'] ?? '',
      categoryId: json['categoryId']?.toString() ?? '',
      categoryName: json['categoryName'] ?? json['category'] ?? '',
      // ← ONLY CHANGE: added json['goinsPrice'] as the first fallback
      // Backend now sends goinsPrice as the canonical field name
      goinsPerUnit: (json['goinsPerUnit'] ?? json['goinsPrice'] ?? json['pointsPerUnit'] ?? json['price'] ?? 0).toInt(),
      unit: json['unit'] ?? 'piece',
      imageUrl: json['imageUrl'],
      amazonUrl: json['amazonUrl'],
      icon: json['icon'],
      isAvailable: json['isAvailable'] ?? json['isActive'] ?? true,
      variantOf: (json['variantOf'] ?? '').toString().isEmpty ? null : json['variantOf'].toString(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'categoryId': categoryId,
      'categoryName': categoryName,
      'goinsPerUnit': goinsPerUnit,
      'unit': unit,
      'imageUrl': imageUrl,
      'amazonUrl': amazonUrl,
      'icon': icon,
      'isAvailable': isAvailable ? 1 : 0,
    };
  }

  factory MaterialItem.fromLocalMap(Map<String, dynamic> map) {
    return MaterialItem(
      id: map['id'] ?? '',
      name: map['name'] ?? '',
      categoryId: map['categoryId'] ?? '',
      categoryName: map['categoryName'] ?? '',
      goinsPerUnit: map['goinsPerUnit'] ?? 0,
      unit: map['unit'] ?? 'piece',
      imageUrl: map['imageUrl'],
      amazonUrl: map['amazonUrl'],
      icon: map['icon'],
      isAvailable: (map['isAvailable'] ?? 1) == 1,
    );
  }
}

// ─── Picked material entry (what the child selected) ─────────────────────────
class PickedMaterial {
  final MaterialItem item;
  int quantity;

  PickedMaterial({required this.item, required this.quantity});

  int get totalGoins => item.goinsPerUnit * quantity;

  Map<String, dynamic> toJson() => {
    'materialId': item.id,
    'materialName': item.name,
    'quantity': quantity,
    'unit': item.unit,
    'goinsPerUnit': item.goinsPerUnit,
    'totalGoins': totalGoins,
  };
}

// ─── Material category ────────────────────────────────────────────────────────
class MaterialCategory {
  final String id;
  final String name;
  final String emoji;        // e.g. "⚙️", "🔋", "🎨"

  const MaterialCategory({
    required this.id,
    required this.name,
    required this.emoji,
  });

  factory MaterialCategory.fromJson(Map<String, dynamic> json) {
    return MaterialCategory(
      id: json['id']?.toString() ?? '',
      name: json['name'] ?? '',
      emoji: json['emoji'] ?? json['icon'] ?? '📦', // ← also reads 'icon' field as fallback
    );
  }

  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'emoji': emoji,
  };
}