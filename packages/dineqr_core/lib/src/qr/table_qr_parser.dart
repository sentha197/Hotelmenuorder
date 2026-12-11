import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../models/order_type.dart';

enum TableQrError {
  empty('No QR code content was found.'),
  unrecognized('This is not a DineQR code.'),
  invalidTable('This QR code points to a table that does not exist.'),
  tableInactive(
    'This table is not taking orders right now. Please ask a staff member.',
  ),
  takeawayUnavailable(
    'Takeaway orders are not being taken right now. Please ask a staff member.',
  ),
  deliveryUnavailable(
    'Delivery orders are not being taken right now. Please call the restaurant.',
  );

  const TableQrError(this.message);

  final String message;
}

sealed class TableQrResult {
  const TableQrResult();
}

final class ValidTableQr extends TableQrResult {
  const ValidTableQr(this.tableNumber, {this.cardKey});

  final int tableNumber;

  /// The key printed on the table's card (`DINEQR:TABLE:05:<key>`,
  /// `<site>/t/05?k=<key>`), which the server needs to start the table's
  /// session; null for a code without one.
  final String? cardKey;
}

/// The restaurant's single takeaway code: an order to collect, with no
/// table.
final class ValidTakeawayQr extends TableQrResult {
  const ValidTakeawayQr();
}

/// The restaurant's single delivery code: an order brought to an address.
final class ValidDeliveryQr extends TableQrResult {
  const ValidDeliveryQr();
}

final class InvalidTableQr extends TableQrResult {
  const InvalidTableQr(this.error);

  final TableQrError error;
}

/// Parses DineQR QR payloads:
///
/// - `DINEQR:TABLE:05:<key>` — order for table 5 (dine-in), with the key
///   printed on its card: the server starts a table session only with it,
///   so knowing a table number is not enough to order from elsewhere;
/// - `DINEQR:TAKEAWAY` — order to collect, no table;
/// - `DINEQR:DELIVERY` — order delivered to an address, no table;
/// - with [webBase] set, the same codes as links to the DineQR web app,
///   `<webBase>/t/05`, `<webBase>/takeaway` and `<webBase>/delivery`, which a phone camera or
///   Google Lens opens in the browser.
///
/// A QR code only says where an order is placed. It never grants access to
/// anything else (staff sign-in is separate), and in production the backend
/// must check the table, and that takeaway orders are open, again when an
/// order is submitted. A link is only read for its table, and only from the
/// configured web app; it is never opened.
abstract final class TableQrParser {
  static const prefix = 'DINEQR:TABLE:';

  /// Where the DineQR web app is served, from
  /// `--dart-define=DINEQR_WEB_URL=https://order.example.com`. When set,
  /// printed codes are links to it ([codeFor]) and such links are accepted;
  /// unset, codes stay the plain payloads above. See [webBaseFor] for the
  /// default.
  static final Uri? webBase = webBaseFor(
    const String.fromEnvironment('DINEQR_WEB_URL'),
    apiDefine: const String.fromEnvironment('DINEQR_API_URL'),
    debug: kDebugMode,
  );

  /// The web app address for these defines. Without [webDefine], a profile
  /// or release build on the deployed API ([ApiConfig.productionUrl], no
  /// `DINEQR_API_URL`) uses that same host, which serves the web app, so a
  /// plain `flutter build` prints codes a phone camera opens. A debug build,
  /// or one on another API, keeps the plain payloads.
  @visibleForTesting
  static Uri? webBaseFor(
    String webDefine, {
    required String apiDefine,
    required bool debug,
  }) {
    final given = webBaseFrom(webDefine);
    if (given != null) return given;
    if (debug || apiDefine.trim().isNotEmpty) return null;
    return webBaseFrom(ApiConfig.productionUrl.toString());
  }

  /// Web app addresses whose table links a scanner accepts by default:
  /// [webBase], the deployed site ([ApiConfig.productionUrl], which serves
  /// the web app) and the API given with `DINEQR_API_URL`. A debug build
  /// scanning a code printed by a release build (a link to the deployed
  /// site) must still recognise it.
  static final List<Uri> acceptedWebBases = acceptedWebBasesFor(
    webBase,
    apiDefine: const String.fromEnvironment('DINEQR_API_URL'),
  );

  @visibleForTesting
  static List<Uri> acceptedWebBasesFor(Uri? base, {required String apiDefine}) {
    final all = <Uri>[
      ?base,
      ?webBaseFrom(ApiConfig.productionUrl.toString()),
      ?webBaseFrom(apiDefine),
    ];
    final seen = <String>{};
    return [
      for (final uri in all)
        if (seen.add(uri.toString().toLowerCase())) uri,
    ];
  }

  /// [value] as a web app address, or null when it is not an absolute
  /// http(s) URL with a host.
  static Uri? webBaseFrom(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !uri.isAbsolute ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    // Scheme, host, port and path only: no query or fragment.
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path.replaceFirst(RegExp(r'/+$'), ''),
    );
  }

  /// The web app link for [table] (or takeaway), e.g.
  /// `https://site/t/05?k=<key>`.
  static String linkFor(int table, Uri base, {String? cardKey}) {
    final root = base.toString().replaceFirst(RegExp(r'/+$'), '');
    if (OrderTables.isTakeaway(table)) return '$root/takeaway';
    if (OrderTables.isDelivery(table)) return '$root/delivery';
    final key = isCardKey(cardKey) ? '?k=$cardKey' : '';
    return '$root/t/${table.toString().padLeft(2, '0')}$key';
  }

  /// What a table's printed code holds: its web link when [webBase] is
  /// set, otherwise its payload; with the table's [cardKey] (from the
  /// server's staff table list) so guests who scan it can start a session.
  static String codeFor(int table, {String? cardKey}) {
    final base = webBase;
    return base == null
        ? payloadFor(table, cardKey: cardKey)
        : linkFor(table, base, cardKey: cardKey);
  }

  static final RegExp _cardKey = RegExp(
    r'^[0-9a-f]{1,64}$',
    caseSensitive: false,
  );

  /// Whether [value] looks like a printed card key (hex).
  static bool isCardKey(String? value) =>
      value != null && _cardKey.hasMatch(value);

  static final RegExp _linkTable = RegExp(
    r'^/t/(\d{1,3})/?$',
    caseSensitive: false,
  );
  static final RegExp _linkTakeaway = RegExp(
    r'^/takeaway/?$',
    caseSensitive: false,
  );
  static final RegExp _linkDelivery = RegExp(
    r'^/delivery/?$',
    caseSensitive: false,
  );

  /// The payload a link from one of [bases] stands for; an empty string for
  /// a link that is not one of them (or not a table link); null when
  /// [value] is not a link at all.
  static String? _payloadOfLink(String value, Iterable<Uri> bases) {
    if (!RegExp(
      r'^[a-z][a-z0-9+.-]*://',
      caseSensitive: false,
    ).hasMatch(value)) {
      return null;
    }
    final uri = Uri.tryParse(value);
    if (uri == null) return '';
    for (final base in bases) {
      if (uri.scheme != base.scheme ||
          uri.host.toLowerCase() != base.host.toLowerCase() ||
          uri.port != base.port) {
        continue;
      }
      final root = base.path.toLowerCase();
      var path = uri.path;
      if (root.isNotEmpty) {
        if (!path.toLowerCase().startsWith('$root/')) continue;
        path = path.substring(root.length);
      }
      final table = _linkTable.firstMatch(path);
      if (table != null) {
        final key = uri.queryParameters['k'];
        return '$prefix${table.group(1)}${isCardKey(key) ? ':$key' : ''}';
      }
      if (_linkTakeaway.hasMatch(path)) return takeawayPayload;
      if (_linkDelivery.hasMatch(path)) return deliveryPayload;
    }
    return '';
  }

  /// The one takeaway code. It carries no table, so every takeaway guest
  /// scans the same code and no duplicate codes can be generated.
  static const takeawayPayload = 'DINEQR:TAKEAWAY';

  /// The one delivery code: guests ordering from home scan or open it.
  static const deliveryPayload = 'DINEQR:DELIVERY';

  /// Codes printed before the DineQR rename keep working.
  static const legacyPrefixes = ['BITEANDDINE:TABLE:'];

  /// Takeaway codes printed while takeaway was called "parcel" (and before
  /// the DineQR rename) keep working.
  static const legacyTakeawayPayloads = ['DINEQR:PARCEL', 'BITEANDDINE:PARCEL'];

  /// Without restaurant configuration, tables are numbered 1 to [maxTable].
  static const maxTable = 30;

  /// The table number, then its card key if the code carries one.
  static final RegExp _tableAndKey = RegExp(
    r'^(\d{1,3})(?::([0-9a-f]{1,64}))?$',
    caseSensitive: false,
  );

  /// [tableExists] and [tableActive] check the number against the
  /// restaurant's configured tables when they are known. [takeawayEnabled]
  /// says whether the restaurant is taking takeaway orders; it defaults to
  /// false so a takeaway code is refused unless the setting says otherwise.
  /// [deliveryEnabled] does the same for the delivery code.
  /// [webBases] are the web app addresses whose links are accepted (by
  /// default [acceptedWebBases]).
  static TableQrResult parse(
    String? raw, {
    bool Function(int table)? tableExists,
    bool Function(int table)? tableActive,
    bool takeawayEnabled = false,
    bool deliveryEnabled = false,
    Iterable<Uri>? webBases,
  }) {
    var value = raw?.trim() ?? '';
    if (value.isEmpty) return const InvalidTableQr(TableQrError.empty);
    final fromLink = _payloadOfLink(value, webBases ?? acceptedWebBases);
    if (fromLink != null) {
      if (fromLink.isEmpty) {
        return const InvalidTableQr(TableQrError.unrecognized);
      }
      value = fromLink;
    }
    final upper = value.toUpperCase();

    if (upper == takeawayPayload || legacyTakeawayPayloads.contains(upper)) {
      return takeawayEnabled
          ? const ValidTakeawayQr()
          : const InvalidTableQr(TableQrError.takeawayUnavailable);
    }

    if (upper == deliveryPayload) {
      return deliveryEnabled
          ? const ValidDeliveryQr()
          : const InvalidTableQr(TableQrError.deliveryUnavailable);
    }

    final matched = [prefix, ...legacyPrefixes].where(upper.startsWith);
    if (matched.isEmpty) {
      return const InvalidTableQr(TableQrError.unrecognized);
    }
    final parts = _tableAndKey.firstMatch(
      value.substring(matched.first.length).trim(),
    );
    if (parts == null) {
      return const InvalidTableQr(TableQrError.unrecognized);
    }
    final table = int.parse(parts.group(1)!);
    // Table zero is the takeaway sentinel, never a real table a code can
    // name (and the regex admits no minus sign for delivery's -1).
    if (!OrderTables.isTable(table)) {
      return const InvalidTableQr(TableQrError.invalidTable);
    }
    final exists = tableExists == null
        ? table >= 1 && table <= maxTable
        : table >= 1 && tableExists(table);
    if (!exists) return const InvalidTableQr(TableQrError.invalidTable);
    if (tableActive != null && !tableActive(table)) {
      return const InvalidTableQr(TableQrError.tableInactive);
    }
    return ValidTableQr(table, cardKey: parts.group(2));
  }

  static String payloadFor(int table, {String? cardKey}) =>
      OrderTables.isTakeaway(table)
      ? takeawayPayload
      : OrderTables.isDelivery(table)
      ? deliveryPayload
      : '$prefix${table.toString().padLeft(2, '0')}'
            '${isCardKey(cardKey) ? ':$cardKey' : ''}';
}
