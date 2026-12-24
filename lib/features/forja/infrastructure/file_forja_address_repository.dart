import '../../../core/infrastructure/json_file_store.dart';
import '../../notifications/domain/relay_url_policy.dart';
import '../domain/forja_address_repository.dart';

class FileForjaAddressRepository implements ForjaAddressRepository {
  const FileForjaAddressRepository(this.store);

  final JsonFileStore store;

  @override
  Future<String?> get() async {
    final items = await store.readAll();
    final value = items.isEmpty ? null : items.first['origin'];
    // An edited file cannot smuggle in an address the policy rejects.
    return value is String ? RelayUrlPolicy.normalize(value) : null;
  }

  @override
  Future<void> set(String? origin) => store.update((items) {
        items.clear();
        if (origin != null) items.add({'origin': origin});
      });

  @override
  Future<void> readCheck() async => get();
}
