import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:weloop_flutter/src/weloop.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const params = FileSelectorParams(
    isCaptureEnabled: false,
    acceptTypes: ['image/png', ''],
    mode: FileSelectorMode.openMultiple,
  );

  late Weloop weloop;

  setUp(() {
    weloop = Weloop(projectId: 'p', tokenProvider: () async => 't');
  });

  tearDown(() {
    weloop.dispose();
    messenger.setMockMethodCallHandler(filesChannel, null);
  });

  test('hands the picked files to the page', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(filesChannel, (call) async {
      calls.add(call);
      return ['content://media/1', 'content://media/2'];
    });
    expect(await weloop.pickFiles(params), [
      'content://media/1',
      'content://media/2',
    ]);
    expect(calls.single.method, 'pick');
    expect(calls.single.arguments, {
      'types': ['image/png'],
      'multiple': true,
      'camera': false,
    });
  });

  test('a failed pick answers the page and reports the error', () async {
    messenger.setMockMethodCallHandler(
      filesChannel,
      (call) async => throw PlatformException(code: 'picker_failed'),
    );
    final reported = expectLater(
      weloop.events,
      emitsError(isA<PlatformException>()),
    );
    expect(await weloop.pickFiles(params), isEmpty);
    await reported;
  });
}
