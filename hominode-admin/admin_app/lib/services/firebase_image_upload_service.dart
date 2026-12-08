import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:hominode_storage/hominode_storage.dart';

/// Private Firebase transport; gallery metadata is committed by server callables.
class FirebaseImageUploadService {
  FirebaseImageUploadService({
    FirebaseStorage? storage,
    ImageCallable? call,
    String? Function()? currentUid,
    this.timeout = const Duration(seconds: 60),
  }) : _storage = storage,
       _call = call,
       _currentUid =
           currentUid ?? (() => FirebaseAuth.instance.currentUser?.uid);

  final FirebaseStorage? _storage;
  final ImageCallable? _call;
  final String? Function() _currentUid;
  final Duration timeout;
  static const supportedFeatures = {
    'facility_payment',
    'facility_refund',
    'apartment',
  };

  late final StorageImageUploadClient _client = StorageImageUploadClient(
    currentUid: _currentUid,
    timeout: timeout,
    call:
        _call ??
        (name, data) async {
          final result =
              await FirebaseFunctions.instanceFor(region: 'asia-southeast1')
                  .httpsCallable(
                    name,
                    options: HttpsCallableOptions(timeout: timeout),
                  )
                  .call<Map<String, dynamic>>(data);
          return Map<String, dynamic>.from(result.data);
        },
    write: (asset, bytes) async {
      final storage = _storage ?? FirebaseStorage.instance;
      if (storage.bucket.replaceFirst(RegExp(r'^gs://'), '') != asset.bucket) {
        throw StateError('The image upload bucket does not match this app.');
      }
      final task = storage
          .ref(asset.storagePath)
          .putData(
            bytes,
            SettableMetadata(
              contentType: asset.contentType,
              cacheControl: 'private, no-store',
              customMetadata: {
                'assetId': asset.assetId,
                'communityId': asset.communityId,
                'ownerId': asset.ownerId,
                'feature': asset.feature,
                'resourceId': asset.resourceId,
              },
            ),
          );
      await task
          .then<void>((_) {})
          .timeout(
            timeout,
            onTimeout: () {
              unawaited(
                task.cancel().then<void>(
                  (_) {},
                  onError: (Object error, StackTrace stack) {
                    // Preserve the original timeout. A failed cancellation must not
                    // become an unhandled asynchronous error or publish an asset.
                  },
                ),
              );
              throw TimeoutException('Image upload timed out.');
            },
          );
    },
  );

  Future<StorageImageAsset> upload({
    required String feature,
    required String resourceId,
    required String contentType,
    required Uint8List bytes,
    String? ownershipScope,
    void Function(StorageImageAsset)? onReserved,
    void Function()? onStored,
  }) {
    if (!supportedFeatures.contains(feature)) {
      throw ArgumentError('This app cannot upload that image type.');
    }
    return _client.upload(
      feature: feature,
      ownershipScope: ownershipScope,
      resourceId: resourceId,
      contentType: contentType,
      bytes: bytes,
      onReserved: onReserved,
      onStored: onStored,
    );
  }

  Future<StorageImageAsset> complete(StorageImageAsset reservation) =>
      _client.complete(reservation);

  Future<Map<String, dynamic>> call(String name, Map<String, dynamic> data) =>
      _client.call(name, data).timeout(timeout);

  Future<Uint8List> read(StorageImageAsset asset) =>
      // Server checks the attached resource's current assigned-Admin audience.
      _client.read(asset, allowAuthorizedViewer: true);

  /// Reauthorize an immutable cached image without downloading its bytes again.
  Future<void> authorizeRead(StorageImageAsset asset) async {
    final uid = _currentUid();
    if (uid == null || asset.state != 'ready') {
      throw StateError('Sign in to read this private image.');
    }
    final result = await call('readStorageImage', {
      'assetId': asset.assetId,
      'knownGeneration': asset.generation,
    });
    if (_currentUid() != uid ||
        result['notModified'] != true ||
        result['assetId'] != asset.assetId ||
        result['generation'] != asset.generation ||
        result['contentType'] != asset.contentType ||
        result['size'] != asset.size) {
      throw const FormatException(
        'Private image access could not be confirmed.',
      );
    }
  }
}
