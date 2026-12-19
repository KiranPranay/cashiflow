import 'package:flutter/material.dart';

/// Status colours Card Ledger needs beyond a ColorScheme: green is kept for
/// paid/settled, amber for due-soon, red for overdue. A host app can register
/// its own copy in `ThemeData.extensions`; otherwise these defaults (the web
/// app's palette) are used and everything else follows the host's ColorScheme.
@immutable
class LedgerPalette extends ThemeExtension<LedgerPalette> {
  const LedgerPalette({
    required this.good,
    required this.goodInk,
    required this.goodWash,
    required this.warn,
    required this.warnInk,
    required this.warnWash,
    required this.bad,
    required this.badInk,
    required this.badWash,
    required this.critical,
    required this.muted,
    required this.faint,
    required this.border,
    required this.track,
  });

  final Color good, goodInk, goodWash;
  final Color warn, warnInk, warnWash;
  final Color bad, badInk, badWash;

  /// A cashback cap that has been reached.
  final Color critical;
  final Color muted, faint, border, track;

  static const light = LedgerPalette(
    good: Color(0xFF1A7F42),
    goodInk: Color(0xFF14683A),
    goodWash: Color(0xFFE8F5EC),
    warn: Color(0xFFA8680B),
    warnInk: Color(0xFF8A5409),
    warnWash: Color(0xFFFBF1DE),
    bad: Color(0xFFBF3535),
    badInk: Color(0xFFA32A2A),
    badWash: Color(0xFFFBECEB),
    critical: Color(0xFFD03B3B),
    muted: Color(0xFF6F6C63),
    faint: Color(0xFF8B887F),
    border: Color(0xFFE2DFD6),
    track: Color(0xFFEBE8E1),
  );

  static const dark = LedgerPalette(
    good: Color(0xFF3FBC66),
    goodInk: Color(0xFF58D182),
    goodWash: Color(0xFF14271C),
    warn: Color(0xFFD99A2B),
    warnInk: Color(0xFFE8B155),
    warnWash: Color(0xFF2A2014),
    bad: Color(0xFFE8615F),
    badInk: Color(0xFFF1817F),
    badWash: Color(0xFF2C1817),
    critical: Color(0xFFF06D6B),
    muted: Color(0xFF93979F),
    faint: Color(0xFF7D828A),
    border: Color(0xFF2C3037),
    track: Color(0xFF292D33),
  );

  static LedgerPalette of(BuildContext context) {
    final t = Theme.of(context);
    return t.extension<LedgerPalette>() ?? (t.brightness == Brightness.dark ? dark : light);
  }

  @override
  LedgerPalette copyWith() => this;

  @override
  LedgerPalette lerp(LedgerPalette? other, double t) {
    if (other == null) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return LedgerPalette(
      good: l(good, other.good),
      goodInk: l(goodInk, other.goodInk),
      goodWash: l(goodWash, other.goodWash),
      warn: l(warn, other.warn),
      warnInk: l(warnInk, other.warnInk),
      warnWash: l(warnWash, other.warnWash),
      bad: l(bad, other.bad),
      badInk: l(badInk, other.badInk),
      badWash: l(badWash, other.badWash),
      critical: l(critical, other.critical),
      muted: l(muted, other.muted),
      faint: l(faint, other.faint),
      border: l(border, other.border),
      track: l(track, other.track),
    );
  }
}

/// The standalone app's look: the web app's warm-paper neutrals and blue accent.
abstract final class CardLedgerTheme {
  static ThemeData light() => _build(
        Brightness.light,
        const ColorScheme(
          brightness: Brightness.light,
          primary: Color(0xFF2A6FD0),
          onPrimary: Colors.white,
          primaryContainer: Color(0xFFDCEAFB),
          onPrimaryContainer: Color(0xFF1D55A8),
          secondary: Color(0xFF55534B),
          onSecondary: Colors.white,
          secondaryContainer: Color(0xFFF1EFEA),
          onSecondaryContainer: Color(0xFF1A1915),
          error: Color(0xFFBF3535),
          onError: Colors.white,
          surface: Color(0xFFFFFFFF),
          onSurface: Color(0xFF1A1915),
          onSurfaceVariant: Color(0xFF6F6C63),
          surfaceContainerLowest: Color(0xFFFFFFFF),
          surfaceContainerLow: Color(0xFFF9F8F5),
          surfaceContainer: Color(0xFFF6F5F2),
          surfaceContainerHigh: Color(0xFFF1EFEA),
          surfaceContainerHighest: Color(0xFFEBE8E1),
          outline: Color(0xFFCFCBC0),
          outlineVariant: Color(0xFFE2DFD6),
        ),
        const Color(0xFFF6F5F2),
        LedgerPalette.light,
      );

  static ThemeData dark() => _build(
        Brightness.dark,
        const ColorScheme(
          brightness: Brightness.dark,
          primary: Color(0xFF5A9BF0),
          onPrimary: Color(0xFF0B1A2E),
          primaryContainer: Color(0xFF16304F),
          onPrimaryContainer: Color(0xFF9CC4F7),
          secondary: Color(0xFFB4B8C0),
          onSecondary: Color(0xFF101114),
          secondaryContainer: Color(0xFF212429),
          onSecondaryContainer: Color(0xFFF0F1F3),
          error: Color(0xFFE8615F),
          onError: Color(0xFF101114),
          surface: Color(0xFF191B1F),
          onSurface: Color(0xFFF0F1F3),
          onSurfaceVariant: Color(0xFF93979F),
          surfaceContainerLowest: Color(0xFF101114),
          surfaceContainerLow: Color(0xFF15171A),
          surfaceContainer: Color(0xFF191B1F),
          surfaceContainerHigh: Color(0xFF212429),
          surfaceContainerHighest: Color(0xFF292D33),
          outline: Color(0xFF3D434B),
          outlineVariant: Color(0xFF2C3037),
        ),
        const Color(0xFF101114),
        LedgerPalette.dark,
      );

  /// A host app's theme, fitted to Card Ledger's screens: the host's colours
  /// and type, with this package's shapes and spacing for cards, bars, fields
  /// and sheets. Without it a host's own choices (card margins, a see-through
  /// app bar, a round button shape) would break the layouts here.
  static ThemeData forHost(ThemeData host) {
    if (host.extension<_Fitted>() != null) return host;
    // here `surface` is what a card is drawn in; a host may draw its cards in
    // another colour than its pages' surface
    final card = host.cardTheme.color ?? host.colorScheme.surface;
    final cs = host.colorScheme.copyWith(
      surface: card,
      // chips and icon circles sit on cards: keep them a shade apart from any
      // colour the host draws its cards in
      surfaceContainerHighest: Color.alphaBlend(host.colorScheme.onSurface.withValues(alpha: 0.1), card),
    );
    final fab = host.floatingActionButtonTheme;
    return _fit(
      host.copyWith(colorScheme: cs),
      host.scaffoldBackgroundColor,
      host.extension<LedgerPalette>() ?? (host.brightness == Brightness.dark ? LedgerPalette.dark : LedgerPalette.light),
    ).copyWith(
      floatingActionButtonTheme: FloatingActionButtonThemeData(backgroundColor: fab.backgroundColor, foregroundColor: fab.foregroundColor),
    );
  }

  static ThemeData _build(Brightness b, ColorScheme cs, Color page, LedgerPalette p) =>
      _fit(ThemeData(useMaterial3: true, brightness: b, colorScheme: cs), page, p);

  static ThemeData _fit(ThemeData base, Color page, LedgerPalette p) {
    final cs = base.colorScheme;
    // iOS shows a grey highlight on press, not a spreading ripple
    final apple = base.platform == TargetPlatform.iOS || base.platform == TargetPlatform.macOS;
    return base.copyWith(
      scaffoldBackgroundColor: page,
      splashFactory: apple ? NoSplash.splashFactory : null,
      extensions: [...base.extensions.values, p, const _Fitted()],
      appBarTheme: AppBarTheme(
        backgroundColor: page,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0.5,
        centerTitle: false,
        titleTextStyle: base.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, color: cs.onSurface),
      ),
      cardTheme: CardThemeData(
        color: cs.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: cs.outlineVariant)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: cs.surface,
        indicatorColor: cs.primaryContainer,
        surfaceTintColor: Colors.transparent,
        labelTextStyle: WidgetStatePropertyAll(base.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600)),
      ),
      dividerTheme: DividerThemeData(color: cs.outlineVariant, space: 1, thickness: 1),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        isDense: true,
        filled: true,
        fillColor: cs.surface,
      ),
      chipTheme: base.chipTheme.copyWith(side: BorderSide(color: cs.outlineVariant)),
      bottomSheetTheme: BottomSheetThemeData(backgroundColor: page, surfaceTintColor: Colors.transparent, showDragHandle: true),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    );
  }
}

/// Marks a theme that already has Card Ledger's shapes.
class _Fitted extends ThemeExtension<_Fitted> {
  const _Fitted();
  @override
  _Fitted copyWith() => this;
  @override
  _Fitted lerp(_Fitted? other, double t) => this;
}
