import 'dart:io';

import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Saves a PDF onto the device, the way a browser downloads one.
///
/// - Android 10+: the public Downloads folder (MediaStore, no permission).
/// - iOS: the app's Documents folder, shown in the Files app under
///   "On My iPhone > DineQR Admin".
/// - Windows, macOS, Linux: the Downloads folder.
/// - Web: the browser's download.
///
/// Where a folder cannot be written (Android 9 and older), the share sheet
/// opens instead so the file can still be saved.
abstract final class PdfDownloads {
  static const _channel = MethodChannel('com.dineqr.admin/downloads');

  /// Returns where the file went, for a confirmation ("Downloads"), or null
  /// when the share sheet was used instead.
  static Future<String?> save(Uint8List bytes, String fileName) async {
    if (bytes.isEmpty) throw StateError('The PDF is empty.');
    if (kIsWeb) {
      await FileExport.sharePdf(bytes, fileName);
      return 'Downloads';
    }
    if (Platform.isAndroid) {
      try {
        final saved = await _channel.invokeMethod<String>('savePdf', {
          'name': fileName,
          'bytes': bytes,
        });
        if (saved != null) return saved;
      } on PlatformException catch (e) {
        if (e.code != 'unsupported') rethrow;
      } on MissingPluginException {
        // Fall through to the share sheet.
      }
      await FileExport.sharePdf(bytes, fileName);
      return null;
    }
    final folder = Platform.isIOS
        ? await getApplicationDocumentsDirectory()
        : await getDownloadsDirectory() ??
              await getApplicationDocumentsDirectory();
    final file = await _uniqueFile(folder, fileName);
    await file.writeAsBytes(bytes, flush: true);
    return Platform.isIOS ? 'Files > DineQR Admin' : file.path;
  }

  /// `DQ-1.pdf`, or `DQ-1 (2).pdf` when that name is taken.
  static Future<File> _uniqueFile(Directory folder, String fileName) async {
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
    final ext = dot > 0 ? fileName.substring(dot) : '';
    var file = File('${folder.path}${Platform.pathSeparator}$fileName');
    for (var n = 2; await file.exists(); n++) {
      file = File('${folder.path}${Platform.pathSeparator}$stem ($n)$ext');
    }
    return file;
  }
}
