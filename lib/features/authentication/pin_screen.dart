import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../../core/providers.dart';

class PinScreen extends ConsumerStatefulWidget {
  const PinScreen({super.key});

  @override
  ConsumerState<PinScreen> createState() => _PinScreenState();
}

class _PinScreenState extends ConsumerState<PinScreen> {
  final _pin = TextEditingController();
  final _confirm = TextEditingController();
  bool _loading = true;
  bool _hasPin = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final hasPin = await ref.read(vaultSecurityProvider).hasPin();
    if (mounted) {
      setState(() {
        _hasPin = hasPin;
        _loading = false;
      });
    }
  }

  Future<void> _submit() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final security = ref.read(vaultSecurityProvider);
    try {
      if (_hasPin) {
        final ok = await security.unlockWithPin(_pin.text);
        if (!ok) {
          if (mounted) {
            setState(() {
              _loading = false;
              _error = 'Incorrect PIN';
            });
          }
          return;
        }
      } else {
        if (_pin.text.length < 6 || !RegExp(r'^\d+$').hasMatch(_pin.text)) {
          if (mounted) {
            setState(() {
              _loading = false;
              _error = 'Use at least 6 digits';
            });
          }
          return;
        }
        if (_pin.text != _confirm.text) {
          if (mounted) {
            setState(() {
              _loading = false;
              _error = 'PIN entries do not match';
            });
          }
          return;
        }
        await security.createPin(_pin.text);
      }
      if (mounted) ref.read(appLockedProvider.notifier).state = false;
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Could not unlock vault: $error';
        });
      }
    }
  }

  Future<void> _biometric() async {
    try {
      final auth = LocalAuthentication();
      final can =
          await auth.canCheckBiometrics || await auth.isDeviceSupported();
      if (!can) {
        if (mounted) {
          setState(() => _error = 'Biometric authentication is unavailable');
        }
        return;
      }
      final ok = await auth.authenticate(
        localizedReason: 'Unlock PrivateVault',
        biometricOnly: true,
      );
      if (!ok) return;
      final unlocked = await ref
          .read(vaultSecurityProvider)
          .unlockWithDeviceKey();
      if (!unlocked) {
        if (mounted) {
          setState(
            () => _error = 'Unlock with your PIN once before using biometrics',
          );
        }
        return;
      }
      if (mounted) ref.read(appLockedProvider.notifier).state = false;
    } catch (error) {
      if (mounted) setState(() => _error = 'Biometric unlock failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final biometricEnabled = ref.watch(biometricUnlockProvider);
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.shield_rounded, size: 72),
                  const SizedBox(height: 16),
                  Text(
                    _hasPin ? 'Unlock PrivateVault' : 'Create your PIN',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _hasPin
                        ? 'Your vault is protected and stored offline.'
                        : 'Choose a PIN with at least 6 digits.',
                  ),
                  const SizedBox(height: 24),
                  TextField(
                    controller: _pin,
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'PIN',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (!_hasPin) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _confirm,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Confirm PIN',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: _submit,
                    child: Text(_hasPin ? 'Unlock' : 'Create PIN'),
                  ),
                  if (_hasPin && biometricEnabled)
                    TextButton.icon(
                      onPressed: _biometric,
                      icon: const Icon(Icons.fingerprint),
                      label: const Text('Use fingerprint or face'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _pin.dispose();
    _confirm.dispose();
    super.dispose();
  }
}
