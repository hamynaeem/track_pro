import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/auth_service.dart';
import '../../core/database/app_database.dart';
import '../../core/providers.dart';
import '../../core/widgets/liquid_glass.dart';

class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key, this.initialSignUp = false});

  final bool initialSignUp;

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _fullName = TextEditingController();
  final _username = TextEditingController();
  final _email = TextEditingController();
  final _loginIdentifier = TextEditingController();
  final _password = TextEditingController();
  final _confirmPassword = TextEditingController();

  late bool _isSignUp = widget.initialSignUp;
  bool _rememberSession = true;
  bool _obscurePassword = true;
  bool _obscureConfirm = true;
  bool _submitting = false;
  String? _errorMessage;
  List<UserRow> _existingUsers = const [];

  Future<void> _showServerConfigDialog() async {
    final api = ref.read(apiClientProvider);
    await api.loadBaseUrl();
    if (!mounted) return;
    var urlVal = api.baseUrl;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('FastAPI Backend Server'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Enter your FastAPI HTTPS server URL to enable multi-device login, email verification, and password reset.',
            ),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: urlVal,
              keyboardType: TextInputType.url,
              autocorrect: false,
              textCapitalization: TextCapitalization.none,
              decoration: const InputDecoration(
                labelText: 'Server HTTPS URL',
                hintText: 'https://api.yourdomain.com',
              ),
              onChanged: (v) => urlVal = v,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (saved == true) {
      await api.setBaseUrl(urlVal);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              api.hasConfiguredServer
                  ? 'Backend server set to ${api.baseUrl}'
                  : 'Cleared backend URL (offline local mode)',
            ),
          ),
        );
      }
    }
  }

  Future<void> _showForgotPasswordDialog() async {
    var emailVal = _loginIdentifier.text.contains('@')
        ? _loginIdentifier.text.trim()
        : _email.text.trim();
    var tokenVal = '';
    var newPassVal = '';
    var confirmPassVal = '';
    var stepReset = false;
    var busy = false;
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text(stepReset ? 'Reset Password' : 'Forgot Password'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                stepReset
                    ? 'Enter the reset code sent to your email and choose a new password.'
                    : 'Enter your account email to receive a password reset code.',
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: emailVal,
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                textCapitalization: TextCapitalization.none,
                decoration: const InputDecoration(labelText: 'Email Address'),
                onChanged: (v) => emailVal = v,
              ),
              if (stepReset) ...[
                const SizedBox(height: 10),
                TextFormField(
                  decoration: const InputDecoration(labelText: 'Reset Code / Token'),
                  onChanged: (v) => tokenVal = v,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'New Password'),
                  onChanged: (v) => newPassVal = v,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Confirm Password'),
                  onChanged: (v) => confirmPassVal = v,
                ),
              ],
              if (err != null) ...[
                const SizedBox(height: 8),
                Text(
                  err!,
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            if (!stepReset)
              TextButton(
                onPressed: () => setDialogState(() {
                  stepReset = true;
                  err = null;
                }),
                child: const Text('I have a code'),
              ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setDialogState(() {
                        busy = true;
                        err = null;
                      });
                      try {
                        final auth = ref.read(authServiceProvider);
                        if (!stepReset) {
                          await auth.requestPasswordReset(emailVal);
                          setDialogState(() {
                            stepReset = true;
                            busy = false;
                          });
                        } else {
                          await auth.resetPasswordWithToken(
                            email: emailVal,
                            token: tokenVal,
                            newPassword: newPassVal,
                            confirmPassword: confirmPassVal,
                          );
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Password reset successful. Sign in with your new password.'),
                              ),
                            );
                          }
                        }
                      } on AuthValidationException catch (e) {
                        setDialogState(() {
                          err = e.message;
                          busy = false;
                        });
                      } catch (e) {
                        setDialogState(() {
                          err = '$e';
                          busy = false;
                        });
                      }
                    },
              child: Text(
                busy
                    ? 'Please wait...'
                    : (stepReset ? 'Reset Password' : 'Send Code'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showVerifyEmailDialog() async {
    var emailVal = _email.text.trim().isNotEmpty
        ? _email.text.trim()
        : (_loginIdentifier.text.contains('@')
              ? _loginIdentifier.text.trim()
              : '');
    var tokenVal = '';
    var busy = false;
    String? err;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('Verify Email'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Enter the verification code sent to your email address.',
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: emailVal,
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                textCapitalization: TextCapitalization.none,
                decoration: const InputDecoration(labelText: 'Email Address'),
                onChanged: (v) => emailVal = v,
              ),
              const SizedBox(height: 10),
              TextFormField(
                decoration: const InputDecoration(labelText: 'Verification Code'),
                onChanged: (v) => tokenVal = v,
              ),
              if (err != null) ...[
                const SizedBox(height: 8),
                Text(
                  err!,
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setDialogState(() {
                        busy = true;
                        err = null;
                      });
                      try {
                        await ref.read(authServiceProvider).verifyEmailWithToken(
                              email: emailVal,
                              token: tokenVal,
                            );
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Email verified successfully'),
                            ),
                          );
                        }
                      } on AuthValidationException catch (e) {
                        setDialogState(() {
                          err = e.message;
                          busy = false;
                        });
                      } catch (e) {
                        setDialogState(() {
                          err = '$e';
                          busy = false;
                        });
                      }
                    },
              child: Text(busy ? 'Verifying...' : 'Verify'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _checkFirstAccountState();
  }

  Future<void> _checkFirstAccountState() async {
    final db = ref.read(databaseProvider);
    await db.initialize();
    final users = await db.listUsers();
    if (!mounted) return;
    setState(() {
      _existingUsers = users;
      if (users.isEmpty) {
        _isSignUp = true;
      }
    });
  }

  @override
  void dispose() {
    _fullName.dispose();
    _username.dispose();
    _email.dispose();
    _loginIdentifier.dispose();
    _password.dispose();
    _confirmPassword.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    setState(() => _errorMessage = null);
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    setState(() => _submitting = true);
    try {
      final auth = ref.read(authServiceProvider);
      final user = _isSignUp
          ? await auth.signUp(
              fullName: _fullName.text,
              username: _username.text,
              email: _email.text,
              password: _password.text,
              confirmPassword: _confirmPassword.text,
              rememberSession: _rememberSession,
            )
          : await auth.login(
              usernameOrEmail: _loginIdentifier.text,
              password: _password.text,
              rememberSession: _rememberSession,
            );
      if (mounted) {
        await activateUserWorkspace(
          ref,
          user,
          isNewSignup: _isSignUp,
        );
      }
    } on AuthValidationException catch (e) {
      if (mounted) setState(() => _errorMessage = e.message);
    } catch (e) {
      if (mounted) setState(() => _errorMessage = 'Authentication failed: $e');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;

    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: dark
                ? const [
                    Color(0xFF071326),
                    Color(0xFF0E1D3A),
                    Color(0xFF070D1D),
                  ]
                : const [
                    Color(0xFFF4F8FF),
                    Color(0xFFE6F0FF),
                    Color(0xFFF8FAFF),
                  ],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: LiquidGlassCard(
                  padding: const EdgeInsets.all(24),
                  borderRadius: 28,
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(22),
                              child: Image.asset(
                                'assets/icons/app_icon.png',
                                width: 84,
                                height: 84,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => Container(
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: scheme.primaryContainer,
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Icon(
                                    Icons.shield_rounded,
                                    size: 36,
                                    color: scheme.onPrimaryContainer,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'TrackPro Vault',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _isSignUp
                              ? 'Create your secure account to manage documents, images & AppLock'
                              : 'Sign in to access your documents, backups & AppLock',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 20),
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment<bool>(
                              value: false,
                              icon: Icon(Icons.login_rounded),
                              label: Text('Login'),
                            ),
                            ButtonSegment<bool>(
                              value: true,
                              icon: Icon(Icons.person_add_alt_1_rounded),
                              label: Text('Sign Up'),
                            ),
                          ],
                          selected: {_isSignUp},
                          onSelectionChanged: (selection) {
                            final nextIsSignUp = selection.first;
                            setState(() {
                              if (!nextIsSignUp &&
                                  _loginIdentifier.text.trim().isEmpty &&
                                  _email.text.trim().isNotEmpty) {
                                _loginIdentifier.text = _email.text.trim();
                              }
                              _isSignUp = nextIsSignUp;
                              _errorMessage = null;
                            });
                          },
                        ),
                        const SizedBox(height: 20),
                        if (_isSignUp) ...[
                          TextFormField(
                            key: const ValueKey('signup_fullname'),
                            controller: _fullName,
                            textCapitalization: TextCapitalization.words,
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              labelText: 'Full Name',
                              prefixIcon: Icon(Icons.badge_outlined),
                              border: OutlineInputBorder(),
                            ),
                            validator: AuthService.validateFullName,
                          ),
                          const SizedBox(height: 12),
                          TextFormField(
                            key: const ValueKey('signup_username'),
                            controller: _username,
                            autocorrect: false,
                            enableSuggestions: false,
                            textCapitalization: TextCapitalization.none,
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              labelText: 'Username',
                              prefixIcon: Icon(Icons.alternate_email_rounded),
                              border: OutlineInputBorder(),
                            ),
                            validator: AuthService.validateUsername,
                          ),
                          const SizedBox(height: 12),
                          TextFormField(
                            key: const ValueKey('signup_email'),
                            controller: _email,
                            keyboardType: TextInputType.emailAddress,
                            autocorrect: false,
                            enableSuggestions: false,
                            textCapitalization: TextCapitalization.none,
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              labelText: 'Email Address',
                              prefixIcon: Icon(Icons.email_outlined),
                              border: OutlineInputBorder(),
                            ),
                            validator: AuthService.validateEmail,
                          ),
                        ] else ...[
                          if (_existingUsers.isNotEmpty) ...[
                            Text(
                              'Saved accounts on this device (tap to fill):',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: scheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: _existingUsers.map((u) {
                                  final selected =
                                      _loginIdentifier.text
                                              .trim()
                                              .toLowerCase() ==
                                          u.email.toLowerCase() ||
                                      _loginIdentifier.text
                                              .trim()
                                              .replaceFirst(
                                                RegExp(r'^@+'),
                                                '',
                                              )
                                              .toLowerCase() ==
                                          u.username.toLowerCase();
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: ActionChip(
                                      avatar: CircleAvatar(
                                        backgroundColor: Color(u.avatarColor),
                                        child: Text(
                                          u.fullName.isNotEmpty
                                              ? u.fullName[0].toUpperCase()
                                              : u.username[0].toUpperCase(),
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      backgroundColor: selected
                                          ? scheme.primaryContainer
                                          : null,
                                      label: Text(
                                        '@${u.username}',
                                        style: TextStyle(
                                          fontWeight: selected
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                        ),
                                      ),
                                      onPressed: () {
                                        setState(() {
                                          _loginIdentifier.text = u.email;
                                          _errorMessage = null;
                                        });
                                      },
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],
                          TextFormField(
                            key: const ValueKey('login_identifier'),
                            controller: _loginIdentifier,
                            keyboardType: TextInputType.emailAddress,
                            autocorrect: false,
                            enableSuggestions: false,
                            textCapitalization: TextCapitalization.none,
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              labelText: 'Email, Username, or Full Name',
                              prefixIcon: Icon(Icons.person_outline_rounded),
                              border: OutlineInputBorder(),
                            ),
                            validator: (v) => (v == null || v.trim().isEmpty)
                                ? 'Enter your email or username'
                                : null,
                          ),
                        ],
                        const SizedBox(height: 12),
                        TextFormField(
                          key: const ValueKey('auth_password'),
                          controller: _password,
                          obscureText: _obscurePassword,
                          keyboardType: TextInputType.visiblePassword,
                          autocorrect: false,
                          enableSuggestions: false,
                          textCapitalization: TextCapitalization.none,
                          textInputAction: _isSignUp
                              ? TextInputAction.next
                              : TextInputAction.done,
                          onFieldSubmitted: (_) {
                            if (!_isSignUp) _submit();
                          },
                          decoration: InputDecoration(
                            labelText: 'Password',
                            helperText: _isSignUp
                                ? 'At least 6 characters with letters & numbers'
                                : null,
                            prefixIcon: const Icon(Icons.lock_outline_rounded),
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: _obscurePassword
                                  ? 'Show password'
                                  : 'Hide password',
                              onPressed: () => setState(
                                () => _obscurePassword = !_obscurePassword,
                              ),
                              icon: Icon(
                                _obscurePassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                          validator: _isSignUp
                              ? AuthService.validatePassword
                              : (v) => (v == null || v.isEmpty)
                                    ? 'Enter your password'
                                    : null,
                        ),
                        if (_isSignUp) ...[
                          const SizedBox(height: 12),
                          TextFormField(
                            key: const ValueKey('signup_confirm_password'),
                            controller: _confirmPassword,
                            obscureText: _obscureConfirm,
                            keyboardType: TextInputType.visiblePassword,
                            autocorrect: false,
                            enableSuggestions: false,
                            textCapitalization: TextCapitalization.none,
                            textInputAction: TextInputAction.done,
                            onFieldSubmitted: (_) => _submit(),
                            decoration: InputDecoration(
                              labelText: 'Confirm Password',
                              prefixIcon: const Icon(
                                Icons.verified_user_outlined,
                              ),
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                onPressed: () => setState(
                                  () => _obscureConfirm = !_obscureConfirm,
                                ),
                                icon: Icon(
                                  _obscureConfirm
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                              ),
                            ),
                            validator: (v) {
                              if (v == null || v.isEmpty) {
                                return 'Please confirm your password';
                              }
                              if (v.trim() != _password.text.trim()) {
                                return 'Passwords do not match';
                              }
                              return null;
                            },
                          ),
                        ],
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _rememberSession,
                          onChanged: (value) => setState(
                            () => _rememberSession = value ?? true,
                          ),
                          title: const Text('Remember login session'),
                        ),
                        if (!_isSignUp)
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            spacing: 8,
                            children: [
                              TextButton(
                                onPressed: _showForgotPasswordDialog,
                                child: const Text('Forgot Password?'),
                              ),
                              TextButton(
                                onPressed: _showVerifyEmailDialog,
                                child: const Text('Verify Email'),
                              ),
                            ],
                          ),
                        if (_errorMessage != null) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: scheme.errorContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.error_outline_rounded,
                                  color: scheme.onErrorContainer,
                                  size: 20,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _errorMessage!,
                                    style: TextStyle(
                                      color: scheme.onErrorContainer,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          key: const ValueKey('auth_submit_button'),
                          onPressed: _submitting ? null : _submit,
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          icon: _submitting
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Icon(
                                  _isSignUp
                                      ? Icons.person_add_rounded
                                      : Icons.login_rounded,
                                ),
                          label: Text(
                            _submitting
                                ? 'Please wait...'
                                : (_isSignUp ? 'Create Account' : 'Sign In'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: _showServerConfigDialog,
                          icon: const Icon(Icons.dns_outlined, size: 18),
                          label: const Text('Backend Server URL (Multi-Device)'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
