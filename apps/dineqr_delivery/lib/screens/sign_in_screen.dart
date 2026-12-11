import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../state/partner_controller.dart';

enum _Step { phone, code, register }

/// Sign-in with a code sent by SMS. A new number registers (name and
/// vehicle) and then waits for the restaurant to verify it.
class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key});

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  final _name = TextEditingController();
  final _vehicleNumber = TextEditingController();
  var _vehicle = VehicleType.motorbike;
  var _step = _Step.phone;
  bool _busy = false;
  String? _error;
  PartnerCodeSent? _sent;
  String? _registrationToken;
  int _resendIn = 0;
  Timer? _resendTimer;

  static final _phonePattern = RegExp(r'^(\+\d{8,15}|0?\d{10})$');

  String get _phoneValue => _phone.text.replaceAll(RegExp(r'[\s-]'), '');

  @override
  void dispose() {
    _resendTimer?.cancel();
    _phone.dispose();
    _code.dispose();
    _name.dispose();
    _vehicleNumber.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on ApiException catch (error) {
      if (mounted) {
        setState(
          () => _error = error.isOffline
              ? 'No connection. Check your internet and try again.'
              : error.message,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendCode() async {
    if (!_phonePattern.hasMatch(_phoneValue)) {
      setState(() => _error = 'Enter your 10-digit mobile number.');
      return;
    }
    await _run(() async {
      final sent = await context.read<PartnerController>().requestCode(
        _phoneValue,
      );
      if (!mounted) return;
      _code.clear();
      setState(() {
        _sent = sent;
        _step = _Step.code;
      });
      _startResendTimer(sent.resendAfter);
    });
  }

  void _startResendTimer(int seconds) {
    _resendTimer?.cancel();
    setState(() => _resendIn = seconds);
    if (seconds <= 0) return;
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return timer.cancel();
      setState(() => _resendIn = _resendIn > 0 ? _resendIn - 1 : 0);
      if (_resendIn == 0) timer.cancel();
    });
  }

  Future<void> _verify() async {
    final length = _sent?.codeLength ?? 6;
    if (_code.text.trim().length != length) {
      setState(() => _error = 'Enter the $length-digit code from the SMS.');
      return;
    }
    await _run(() async {
      final result = await context.read<PartnerController>().verifyCode(
        _phoneValue,
        _code.text,
      );
      if (!mounted || !result.needsRegistration) return;
      setState(() {
        _registrationToken = result.registrationToken;
        _step = _Step.register;
      });
    });
  }

  Future<void> _register() async {
    final token = _registrationToken;
    if (token == null) return;
    if (_name.text.trim().length < 2) {
      setState(() => _error = 'Enter your full name.');
      return;
    }
    if (_vehicle.isMotorised && _vehicleNumber.text.trim().isEmpty) {
      setState(() => _error = 'Enter your vehicle number.');
      return;
    }
    await _run(
      () => context.read<PartnerController>().register(
        registrationToken: token,
        name: _name.text,
        vehicleType: _vehicle,
        vehicleNumber: _vehicleNumber.text,
      ),
    );
  }

  void _back() => setState(() {
    _error = null;
    _step = _Step.phone;
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.xxl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: AnimatedSize(
                duration: const Duration(milliseconds: 200),
                alignment: Alignment.topCenter,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Center(child: DineQrMark(size: 84)),
                    const SizedBox(height: AppSpacing.lg),
                    const Text(
                      'DineQR Delivery',
                      textAlign: TextAlign.center,
                      style: AppTypography.headline,
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      switch (_step) {
                        _Step.phone => 'Sign in with your mobile number.',
                        _Step.code =>
                          'Enter the code sent to ${_sent?.maskedPhone ?? 'your phone'}.',
                        _Step.register => 'New here? Tell us who you are.',
                      },
                      textAlign: TextAlign.center,
                      style: AppTypography.bodySecondary,
                    ),
                    const SizedBox(height: AppSpacing.xxl),
                    ...switch (_step) {
                      _Step.phone => _phoneStep(),
                      _Step.code => _codeStep(),
                      _Step.register => _registerStep(),
                    },
                    if (_error case final error?) ...[
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        error,
                        textAlign: TextAlign.center,
                        style: AppTypography.bodySecondary.copyWith(
                          color: AppColors.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _phoneStep() => [
    TextField(
      key: const ValueKey('phone'),
      controller: _phone,
      keyboardType: TextInputType.phone,
      autofillHints: const [AutofillHints.telephoneNumber],
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[0-9+\s-]')),
        LengthLimitingTextInputFormatter(16),
      ],
      decoration: const InputDecoration(
        labelText: 'Mobile number',
        prefixIcon: Icon(Icons.phone_iphone_rounded),
      ),
      onSubmitted: (_) => _sendCode(),
    ),
    const SizedBox(height: AppSpacing.lg),
    PrimaryButton(
      label: 'Send code',
      icon: Icons.sms_outlined,
      isLoading: _busy,
      onPressed: _busy ? null : _sendCode,
    ),
  ];

  List<Widget> _codeStep() => [
    TextField(
      key: const ValueKey('code'),
      controller: _code,
      autofocus: true,
      keyboardType: TextInputType.number,
      autofillHints: const [AutofillHints.oneTimeCode],
      textAlign: TextAlign.center,
      style: AppTypography.headline.copyWith(letterSpacing: 8),
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(_sent?.codeLength ?? 6),
      ],
      decoration: const InputDecoration(labelText: 'Code'),
      onSubmitted: (_) => _verify(),
    ),
    const SizedBox(height: AppSpacing.lg),
    PrimaryButton(
      label: 'Verify',
      icon: Icons.verified_user_outlined,
      isLoading: _busy,
      onPressed: _busy ? null : _verify,
    ),
    const SizedBox(height: AppSpacing.sm),
    Wrap(
      alignment: WrapAlignment.spaceBetween,
      children: [
        TextButton(
          onPressed: _busy ? null : _back,
          child: const Text('Change number'),
        ),
        TextButton(
          onPressed: _busy || _resendIn > 0 ? null : _sendCode,
          child: Text(
            _resendIn > 0 ? 'Resend in ${_resendIn}s' : 'Resend code',
          ),
        ),
      ],
    ),
  ];

  List<Widget> _registerStep() => [
    TextField(
      key: const ValueKey('name'),
      controller: _name,
      textCapitalization: TextCapitalization.words,
      autofillHints: const [AutofillHints.name],
      decoration: const InputDecoration(
        labelText: 'Full name',
        prefixIcon: Icon(Icons.person_outline_rounded),
      ),
    ),
    const SizedBox(height: AppSpacing.lg),
    const Text('Vehicle', style: AppTypography.label),
    const SizedBox(height: AppSpacing.xs),
    VehiclePicker(
      value: _vehicle,
      onChanged: (v) => setState(() => _vehicle = v),
    ),
    if (_vehicle.isMotorised) ...[
      const SizedBox(height: AppSpacing.lg),
      TextField(
        key: const ValueKey('vehicle-number'),
        controller: _vehicleNumber,
        textCapitalization: TextCapitalization.characters,
        decoration: const InputDecoration(
          labelText: 'Vehicle number',
          hintText: 'e.g. TN 09 AB 1234',
          prefixIcon: Icon(Icons.pin_outlined),
        ),
      ),
    ],
    const SizedBox(height: AppSpacing.xl),
    PrimaryButton(
      label: 'Create account',
      icon: Icons.check_rounded,
      isLoading: _busy,
      onPressed: _busy ? null : _register,
    ),
    const SizedBox(height: AppSpacing.sm),
    Text(
      'The restaurant checks new partners before they can take orders.',
      textAlign: TextAlign.center,
      style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
    ),
  ];
}

/// The vehicle types as chips.
class VehiclePicker extends StatelessWidget {
  const VehiclePicker({
    required this.value,
    required this.onChanged,
    super.key,
  });

  final VehicleType value;
  final ValueChanged<VehicleType> onChanged;

  static IconData iconOf(VehicleType type) => switch (type) {
    VehicleType.bicycle => Icons.pedal_bike_rounded,
    VehicleType.car => Icons.directions_car_rounded,
    VehicleType.onFoot => Icons.directions_walk_rounded,
    VehicleType.scooter => Icons.moped_rounded,
    _ => Icons.two_wheeler_rounded,
  };

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: [
        for (final type in VehicleType.values)
          ChoiceChip(
            avatar: Icon(iconOf(type), size: 18),
            label: Text(type.label),
            selected: type == value,
            onSelected: (_) => onChanged(type),
          ),
      ],
    );
  }
}
