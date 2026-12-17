import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:weloop_flutter/weloop_flutter.dart';

class _FakeFileSelector extends FileSelectorPlatform {
  Object? error;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    if (error case final error?) {
      throw error;
    }
    return XFile('/cache/photo 1.png');
  }
}

void main() {
  const params = FileSelectorParams(
    isCaptureEnabled: false,
    acceptTypes: ['image/png'],
    mode: FileSelectorMode.open,
  );

  late _FakeFileSelector selector;
  late Weloop weloop;

  setUp(() {
    selector = _FakeFileSelector();
    FileSelectorPlatform.instance = selector;
    weloop = Weloop(projectId: 'p', tokenProvider: () async => 't');
  });

  tearDown(() => weloop.dispose());

  test('hands the picked file to the page', () async {
    expect(await weloop.pickFiles(params), ['file:///cache/photo%201.png']);
  });

  test('a failed pick answers the page and reports the error', () async {
    final error = ArgumentError('unknown size');
    selector.error = error;
    final reported = expectLater(weloop.events, emitsError(error));
    expect(await weloop.pickFiles(params), isEmpty);
    await reported;

    selector.error = null;
    expect(await weloop.pickFiles(params), hasLength(1));
  });
}
