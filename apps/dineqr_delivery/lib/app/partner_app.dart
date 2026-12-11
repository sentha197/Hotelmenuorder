import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../screens/home_screen.dart';
import '../screens/sign_in_screen.dart';
import '../state/location_tracker.dart';
import '../state/partner_controller.dart';
import 'dependencies.dart';

abstract final class PartnerColors {
  static const canvas = Color(0xFFF5F3F2);
  static const line = Color(0xFFE7E1DF);
  static const online = AppColors.success;
  static const offline = Color(0xFF6B6B6B);
}

abstract final class PartnerTheme {
  static ThemeData light() {
    final base = AppTheme.light();
    return base.copyWith(
      scaffoldBackgroundColor: PartnerColors.canvas,
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: Colors.white,
        centerTitle: false,
      ),
    );
  }
}

/// The delivery partner app: sign in with an SMS code, go online, accept
/// orders, and deliver them with the GPS shared live.
class DineQrDeliveryApp extends StatefulWidget {
  const DineQrDeliveryApp({required this.dependencies, super.key});

  final PartnerDependencies dependencies;

  @override
  State<DineQrDeliveryApp> createState() => _DineQrDeliveryAppState();
}

class _DineQrDeliveryAppState extends State<DineQrDeliveryApp>
    with WidgetsBindingObserver {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<String>? _notices;

  PartnerController get _controller => widget.dependencies.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _notices = _controller.notices.listen((text) {
      _messenger.currentState
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _controller.setForeground(state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_notices?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<PartnerController>.value(value: _controller),
        ChangeNotifierProvider<LocationTracker>.value(
          value: widget.dependencies.tracker,
        ),
      ],
      child: MaterialApp(
        title: 'DineQR Delivery',
        debugShowCheckedModeBanner: false,
        theme: PartnerTheme.light(),
        scaffoldMessengerKey: _messenger,
        home: const _PhaseSwitch(),
      ),
    );
  }
}

class _PhaseSwitch extends StatelessWidget {
  const _PhaseSwitch();

  @override
  Widget build(BuildContext context) {
    final phase = context.select<PartnerController, PartnerPhase>(
      (c) => c.phase,
    );
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: switch (phase) {
        PartnerPhase.starting => const _Splash(key: ValueKey('splash')),
        PartnerPhase.signedOut => const SignInScreen(key: ValueKey('sign-in')),
        PartnerPhase.signedIn => const HomeScreen(key: ValueKey('home')),
        PartnerPhase.unreachable => const _Unreachable(
          key: ValueKey('unreachable'),
        ),
      },
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Colors.white,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DineQrMark(size: 96),
            SizedBox(height: AppSpacing.xl),
            Text('DineQR Delivery', style: AppTypography.sectionTitle),
            SizedBox(height: AppSpacing.xl),
            SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            ),
          ],
        ),
      ),
    );
  }
}

class _Unreachable extends StatelessWidget {
  const _Unreachable({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: EmptyState(
          icon: Icons.wifi_off_rounded,
          title: 'Cannot reach DineQR',
          message:
              'Check your internet connection. You are still signed in; '
              'nothing is lost.',
          actionLabel: 'Try again',
          onAction: () => unawaited(context.read<PartnerController>().start()),
        ),
      ),
    );
  }
}

/// Shown when the build has no usable server address.
class PartnerNotConfiguredApp extends StatelessWidget {
  const PartnerNotConfiguredApp({super.key, this.issue});

  final ApiConfigIssue? issue;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DineQR Delivery',
      debugShowCheckedModeBanner: false,
      theme: PartnerTheme.light(),
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.xxxl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const DineQrMark(size: 110),
                  const SizedBox(height: AppSpacing.xl),
                  Text(
                    issue?.title ?? 'DineQR Delivery is not connected',
                    textAlign: TextAlign.center,
                    style: AppTypography.sectionTitle.copyWith(fontSize: 18),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    issue?.detail ??
                        'This build has no server address. Build it with '
                            '--dart-define=DINEQR_API_URL=<server URL>.',
                    textAlign: TextAlign.center,
                    style: AppTypography.bodySecondary.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
