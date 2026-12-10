// OHOS is an authenticated supplementary asset of the existing generation.
// Keep this tool outside cargokit.yaml's hash_inputs: changing the publisher
// must not invalidate binaries whose Rust and bridge inputs are unchanged.
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:build_tool/src/cargo.dart';
import 'package:build_tool/src/crate_hash.dart';
import 'package:build_tool/src/options.dart';
import 'package:build_tool/src/precompiled_generation.dart';
import 'package:build_tool/src/verify_binaries.dart';
import 'package:crypto/crypto.dart';
import 'package:ed25519_edwards/ed25519_edwards.dart';
import 'package:hex/hex.dart';

const assetName = 'aarch64-unknown-linux-ohos_libfjs.so';

class OhosPrecompiled {
  OhosPrecompiled(this.manifestDir)
      : configuration = CargokitCrateOptions.load(manifestDir: manifestDir),
        generation = CrateHash.compute(manifestDir);

  final String manifestDir;
  final CargokitCrateOptions configuration;
  final String generation;

  PrecompiledBinaries get precompiled => configuration.precompiledBinaries!;
  String get tag => 'precompiled_$generation';
  Directory get cache => Directory('build/native/fjs-precompiled/$generation')
    ..createSync(recursive: true);

  Future<List<int>?> download(String name) async {
    final uri = Uri.parse('${precompiled.uriPrefix}$generation/$name');
    final temporary = File('${cache.path}/$name.download.$pid');
    try {
      final result = await Process.run(
          'curl',
          [
            '--location',
            '--silent',
            '--show-error',
            '--connect-timeout',
            '20',
            '--max-time',
            '300',
            '--output',
            temporary.path,
            '--write-out',
            '%{http_code}',
            uri.toString(),
          ],
          runInShell: Platform.isWindows);
      if (result.exitCode != 0) {
        throw HttpException('Download failed (${result.exitCode}): $uri',
            uri: uri);
      }
      final status = int.parse((result.stdout as String).trim());
      if (status == 404) return null;
      if (status != 200) throw HttpException('HTTP $status: $uri', uri: uri);
      return temporary.readAsBytesSync();
    } finally {
      if (temporary.existsSync()) temporary.deleteSync();
    }
  }

  void write(String name, List<int> bytes) {
    final file = File('${cache.path}/$name');
    final temporary = File('${file.path}.staging.$pid');
    temporary.writeAsBytesSync(bytes, flush: true);
    temporary.renameSync(file.path);
  }

  Future<void> verifyBase() async {
    if (configuration.precompiledBinaries == null ||
        precompiled.buildRecipe == null) {
      throw StateError('The crate needs a signed precompiled build recipe.');
    }
    final manifestFile = File('${cache.path}/completion.json');
    final signatureFile = File('${cache.path}/completion.json.sig');
    final cached = manifestFile.existsSync() && signatureFile.existsSync();
    final bytes = cached
        ? manifestFile.readAsBytesSync()
        : await download('completion.json');
    final signature = cached
        ? signatureFile.readAsBytesSync()
        : await download('completion.json.sig');
    if (bytes == null || signature == null) {
      throw StateError(
          'Publish the base generation $tag before its OHOS supplement.');
    }
    final manifest = PrecompiledGenerationManifest.parse(bytes);
    manifest.verifySignature(precompiled.publicKey, signature);
    manifest.validateFor(
      generationHash: generation,
      recipe: precompiled.buildRecipe!,
      expectedAssetNames: expectedGenerationAssetNames(
        recipe: precompiled.buildRecipe!,
        precompiled: precompiled,
        libraryName: CrateInfo.load(manifestDir).packageName,
      ),
    );
    if (!cached) {
      write('completion.json', bytes);
      write('completion.json.sig', signature);
    }
  }

  void verifyElf(List<int> bytes) {
    if (bytes.length < 64 ||
        bytes[0] != 0x7f ||
        bytes[1] != 0x45 ||
        bytes[2] != 0x4c ||
        bytes[3] != 0x46 ||
        bytes[4] != 2 ||
        bytes[5] != 1 ||
        bytes[18] != 0xb7 ||
        bytes[19] != 0) {
      throw StateError('Expected an ELF64 little-endian AArch64 library.');
    }
  }

  void verify(List<int> bytes, List<int> signature) {
    verifyElf(bytes);
    verifyPrecompiledAssetMetadataSignature(
      precompiled.publicKey,
      generationHash: generation,
      name: assetName,
      length: bytes.length,
      sha256: sha256.convert(bytes).toString(),
      signature: signature,
    );
  }

  Future<List<int>?> fetch() async {
    await verifyBase();
    final file = File('${cache.path}/$assetName');
    final signatureFile = File('${file.path}.sig');
    final cached = file.existsSync() && signatureFile.existsSync();
    final bytes = cached ? file.readAsBytesSync() : await download(assetName);
    final signature = cached
        ? signatureFile.readAsBytesSync()
        : await download('$assetName.sig');
    if (bytes == null || signature == null) {
      return null;
    }
    verify(bytes, signature);
    if (!cached) {
      write(assetName, bytes);
      write('$assetName.sig', signature);
    }
    return bytes;
  }

  Future<Map<String, Object>> prepare(Directory output) async {
    output.createSync(recursive: true);
    final ready = await fetch();
    if (ready != null) {
      verifyElf(ready);
      File('${output.path}/$assetName').writeAsBytesSync(ready, flush: true);
    }
    return {
      'generation': generation,
      'tag': tag,
      'asset': assetName,
      'ready': ready != null,
      'needs_build': ready == null,
    };
  }

  Future<void> sign(Directory output, String? expectedSha256) async {
    await verifyBase();
    final encoded = Platform.environment['PRIVATE_KEY'];
    if (encoded == null) {
      throw StateError('PRIVATE_KEY is required for signing.');
    }
    if (!RegExp(r'^[0-9a-fA-F]{128}$').hasMatch(encoded.trim())) {
      throw StateError(
          'Expected a 64-byte Ed25519 private key in hexadecimal.');
    }
    final bytes = HEX.decode(encoded.trim());
    if (bytes.length != 64) {
      throw StateError('Expected a 64-byte Ed25519 private key.');
    }
    final key = PrivateKey(bytes);
    if (HEX.encode(public(key).bytes) !=
        HEX.encode(precompiled.publicKey.bytes)) {
      throw StateError('Signing key does not match the crate public key.');
    }
    final file = File('${output.path}/$assetName');
    final library = file.readAsBytesSync();
    verifyElf(library);
    if (expectedSha256 != null &&
        sha256.convert(library).toString() != expectedSha256) {
      throw StateError('OHOS binary does not match the approved SHA-256.');
    }
    final signature = signPrecompiledAssetMetadata(
      key,
      generationHash: generation,
      name: assetName,
      length: library.length,
      sha256: sha256.convert(library).toString(),
    );
    verify(library, signature);
    File('${file.path}.sig').writeAsBytesSync(signature, flush: true);
    stdout.writeln(jsonEncode({
      'tag': tag,
      'asset': assetName,
      'sha256': sha256.convert(library).toString()
    }));
  }
}

Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption('manifest-dir', defaultsTo: 'libfjs')
    ..addOption('expected-sha256')
    ..addOption('output-dir', defaultsTo: 'build/generation-ohos');
  try {
    final args = parser.parse(arguments);
    if (args.rest.length != 1) {
      throw ArgumentError('Use hash, prepare, fetch or sign.');
    }
    final tool = OhosPrecompiled(args['manifest-dir'] as String);
    final output = Directory(args['output-dir'] as String);
    switch (args.rest.single) {
      case 'hash':
        stdout.writeln(tool.generation);
      case 'prepare':
        stdout.writeln(jsonEncode(await tool.prepare(output)));
      case 'fetch':
        final bytes = await tool.fetch();
        if (bytes == null) {
          throw StateError(
              'The signed OHOS supplement is missing from ${tool.tag}.');
        }
        output.createSync(recursive: true);
        File('${output.path}/libfjs.so').writeAsBytesSync(bytes, flush: true);
        stdout.writeln('Fetched signed OHOS fjs generation ${tool.generation}');
      case 'sign':
        await tool.sign(output, args['expected-sha256'] as String?);
      default:
        throw ArgumentError('Unknown command: ${args.rest.single}');
    }
  } catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
}
