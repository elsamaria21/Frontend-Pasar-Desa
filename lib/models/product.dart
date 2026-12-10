class Product {
  final String id;
  final String name;
  final String shortName;
  final String seller;
  final String category;
  final int price;
  final String unit;
  final String image;
  final double rating;
  final int stock;

  // Label "Terlaris" tidak disimpan di produk: dihitung otomatis dari jumlah terjual (lihat terlarisIds).
  bool get isTerlaris => terlarisIds.contains(id);

  // Jumlah terjual asli dari server (0 bila belum ada data).
  int get terjual => terjualById[id] ?? 0;

  const Product({
    required this.id,
    required this.name,
    required this.shortName,
    required this.seller,
    required this.category,
    required this.price,
    required this.unit,
    required this.image,
    required this.rating,
    required this.stock,
  });
}

// Id produk dengan penjualan tertinggi. Diisi ProductRepository setiap kali data produk dimuat dari server.
final Set<String> terlarisIds = {};

// Jumlah terjual per id produk, dari server.
final Map<String, int> terjualById = {};

final List<Product> products = [];
final List<Product> featuredProducts = [];

void setCatalog(List<Product> source) {
  products
    ..clear()
    ..addAll(source);

  featuredProducts
    ..clear()
    ..addAll(source.where((p) => p.stock > 0).take(4));
}

List<Product> productsOfCategory(String categoryTitle) {
  return products.where((p) => p.category == categoryTitle).toList();
}
