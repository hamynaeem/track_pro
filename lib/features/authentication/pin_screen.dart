import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../../core/providers.dart';
import '../../core/services/native_bridge_service.dart';
import '../../core/widgets/pattern_lock_widget.dart';

class PinScreen extends ConsumerStatefulWidget {
  const PinScreen({super.key});

  @override
  ConsumerState<PinScreen> createState() => _PinScreenState();
}

class _PinScreenState extends ConsumerState<PinScreen> {
  final _pin = TextEditingController();
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _verifyPin() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cfg = ref.read(appLockConfigProvider);
      var ok = false;
      if (cfg.hasSecret) {
        final actual = await NativeBridgeService.hashAppLockSecret(
          _pin.text.trim(),
          cfg.secretSalt,
        );
        ok = actual == cfg.secretHash;
      }
      if (!ok) {
        ok = await ref
            .read(vaultSecurityProvider)
            .unlockWithPin(_pin.text.trim());
      }
      if (!ok) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = 'Incorrect PIN';
          });
        }
        return;
      }
      await ref.read(vaultSecurityProvider).unlockWithDeviceKey();
      if (mounted) ref.read(appLockedProvider.notifier).state = false;
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Unlock failed: $e';
        });
      }
    }
  }

  Future<void> _verifyPattern(List<int> nodes) async {
    if (nodes.length < 4) {
      setState(() => _error = 'Connect at least 4 dots');
      return;
    }
    final cfg = ref.read(appLockConfigProvider);
    final encoded = PatternLockWidget.encodePattern(nodes);
    final actual = await NativeBridgeService.hashAppLockSecret(
      encoded,
      cfg.secretSalt,
    );
    if (actual == cfg.secretHash) {
      await ref.read(vaultSecurityProvider).unlockWithDeviceKey();
      if (mounted) ref.read(appLockedProvider.notifier).state = false;
    } else {
      if (mounted) setState(() => _error = 'Incorrect pattern');
    }
  }

  Future<void> _biometric() async {
    try {
      final auth = LocalAuthentication();
      final can =
          await auth.canCheckBiometrics || await auth.isDeviceSupported();
      if (!can) {
        if (mounted) {
          setState(() => _error = 'Biometric authentication unavailable');
        }
        return;
      }
      final ok = await auth.authenticate(
        localizedReason: 'Unlock TrackPro Vault',
        biometricOnly: true,
      );
      if (!ok) return;
      await ref.read(vaultSecurityProvider).unlockWithDeviceKey();
      if (mounted) ref.read(appLockedProvider.notifier).state = false;
    } catch (error) {
      if (mounted) setState(() => _error = 'Biometric unlock failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cfg = ref.watch(appLockConfigProvider);
    final biometricEnabled =
        ref.watch(biometricUnlockProvider) || cfg.biometricEnabled;
    final usePattern = cfg.hasSecret && cfg.lockMethod == 'pattern';

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.lock_person_rounded,
                    size: 68,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Unlock TrackPro Vault',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    usePattern
                        ? 'Draw your AppLock pattern to unlock'
                        : 'Enter your PIN to continue',
                  ),
                  const SizedBox(height: 24),
                  if (usePattern)
                    PatternLockWidget(
                      size: 250,
                      hasError: _error != null,
                      onCompleted: _verifyPattern,
                    )
                  else ...[
                    TextField(
                      controller: _pin,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      onSubmitted: (_) => _verifyPin(),
                      decoration: const InputDecoration(
                        labelText: 'PIN',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _loading ? null : _verifyPin,
                      icon: const Icon(Icons.lock_open_rounded),
                      label: Text(_loading ? 'Verifying...' : 'Unlock'),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (biometricEnabled) ...[
                    const SizedBox(height: 12),
                    TextButton.icon(
                      onPressed: _biometric,
                      icon: const Icon(Icons.fingerprint_rounded),
                      label: const Text('Unlock with Biometrics'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
