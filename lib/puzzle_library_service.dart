import 'package:firebase_storage/firebase_storage.dart';

class PuzzleLibraryService {
  PuzzleLibraryService._();

  static final instance = PuzzleLibraryService._();
  final _storage = FirebaseStorage.instance;

  Future<String?> downloadUrlFor(String? storagePath) async {
    if (storagePath == null || storagePath.isEmpty) return null;
    return _storage.ref(storagePath).getDownloadURL();
  }
}
