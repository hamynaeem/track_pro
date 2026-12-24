import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/auth_service.dart';
import '../../core/database/app_database.dart';
import '../../core/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/liquid_glass.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _fullName;
  late final TextEditingController _username;
  late final TextEditingController _email;
  int _selectedColor = 0xFF315C9F;
  bool _saving = false;

  static const _colors = [
    0xFF315C9F,
    0xFF2E7D6B,
    0xFF6A4C93,
    0xFFB55D3D,
    0xFF1E6F8E,
    0xFF37474F,
  ];

  @override
  void initState() {
    super.initState();
    final user = ref.read(currentUserProvider);
    _fullName = TextEditingController(text: user?.fullName ?? '');
    _username = TextEditingController(text: user?.username ?? '');
    _email = TextEditingController(text: user?.email ?? '');
    _selectedColor = user?.avatarColor ?? 0xFF315C9F;
  }

  @override
  void dispose() {
    _fullName.dispose();
    _username.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _saveProfile(UserRow user) async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    try {
      final updated = await ref.read(authServiceProvider).updateProfile(
            userId: user.id,
            fullName: _fullName.text,
            username: _username.text,
            email: _email.text,
            avatarColor: _selectedColor,
          );
      ref.read(currentUserProvider.notifier).state = updated;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Profile updated successfully')),
        );
      }
    } on AuthValidationException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _changePasswordDialog(UserRow user) async {
    var currentVal = '';
    var newVal = '';
    var confirmVal = '';
    final dialogFormKey = GlobalKey<FormState>();

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('Change Account Password'),
        content: Form(
          key: dialogFormKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Current password',
                ),
                onChanged: (v) => currentVal = v,
                validator: (v) =>
                    (v == null || v.isEmpty) ? 'Required' : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                obscureText: true,
                decoration: const InputDecoration(labelText: 'New password'),
                onChanged: (v) => newVal = v,
                validator: AuthService.validatePassword,
              ),
              const SizedBox(height: 10),
              TextFormField(
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Confirm new password',
                ),
                onChanged: (v) => confirmVal = v,
                validator: (v) =>
                    v != newVal ? 'Passwords do not match' : null,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              if (!(dialogFormKey.currentState?.validate() ?? false)) return;
              try {
                await ref.read(authServiceProvider).changePassword(
                      userId: user.id,
                      currentPassword: currentVal,
                      newPassword: newVal,
                      confirmPassword: confirmVal,
                    );
                if (dialogContext.mounted) {
                  Navigator.pop(dialogContext, true);
                }
              } on AuthValidationException catch (e) {
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(
                    dialogContext,
                  ).showSnackBar(SnackBar(content: Text(e.message)));
                }
              }
            },
            child: const Text('Update Password'),
          ),
        ],
      ),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Password changed successfully')),
      );
    }
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log out?'),
        content: const Text(
          'You will need to sign in again to access your account. Your local files and settings remain safely stored.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Logout'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(authServiceProvider).logout();
    if (mounted) {
      await activateUserWorkspace(ref, null);
      if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    }
  }

  Future<void> _showRegisteredDevicesDialog() async {
    final auth = ref.read(authServiceProvider);
    List<Map<String, dynamic>> devices = const [];
    String? errorMsg;
    try {
      devices = await auth.listRegisteredDevices();
    } on AuthValidationException catch (e) {
      errorMsg = e.message;
    } catch (e) {
      errorMsg = '$e';
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('Registered Devices'),
          content: SizedBox(
            width: 360,
            child: errorMsg != null
                ? Text(errorMsg)
                : devices.isEmpty
                ? const Text('No active device sessions found on server.')
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: devices.map((d) {
                      final id = (d['device_id'] ?? d['id'] ?? '').toString();
                      final name =
                          (d['device_name'] ?? d['platform'] ?? 'Android Device')
                              .toString();
                      final lastSeen = (d['last_seen'] ?? '').toString();
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.phone_android_rounded),
                        title: Text(name),
                        subtitle: Text(
                          lastSeen.isNotEmpty ? 'Last active: $lastSeen' : id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: IconButton(
                          tooltip: 'Revoke device',
                          icon: Icon(
                            Icons.logout_rounded,
                            color: Theme.of(ctx).colorScheme.error,
                          ),
                          onPressed: () async {
                            try {
                              await auth.revokeDeviceSession(id);
                              setDialogState(() {
                                devices = devices
                                    .where(
                                      (item) =>
                                          (item['device_id'] ?? item['id'])
                                              .toString() !=
                                          id,
                                    )
                                    .toList();
                              });
                            } catch (e) {
                              if (ctx.mounted) {
                                ScaffoldMessenger.of(ctx).showSnackBar(
                                  SnackBar(content: Text('Revoke failed: $e')),
                                );
                              }
                            }
                          },
                        ),
                      );
                    }).toList(),
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    if (user == null) {
      return const Scaffold(body: Center(child: Text('Not signed in')));
    }
    final initials = user.fullName.trim().isNotEmpty
        ? user.fullName
              .trim()
              .split(RegExp(r'\s+'))
              .take(2)
              .map((w) => w[0].toUpperCase())
              .join()
        : user.username[0].toUpperCase();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Account & Profile'),
        actions: [
          IconButton(
            tooltip: 'Logout',
            onPressed: _confirmLogout,
            icon: const Icon(Icons.logout_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            LiquidGlassCard(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  CircleAvatar(
                    radius: 38,
                    backgroundColor: Color(_selectedColor),
                    child: Text(
                      initials,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    user.fullName,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '@${user.username} • Member since ${formatShortDate(user.createdAt)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    children: _colors.map((c) {
                      final selected = c == _selectedColor;
                      return GestureDetector(
                        onTap: () => setState(() => _selectedColor = c),
                        child: CircleAvatar(
                          radius: 15,
                          backgroundColor: Color(c),
                          child: selected
                              ? const Icon(
                                  Icons.check,
                                  size: 16,
                                  color: Colors.white,
                                )
                              : null,
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            LiquidGlassCard(
              padding: const EdgeInsets.all(20),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Profile Details',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _fullName,
                      decoration: const InputDecoration(
                        labelText: 'Full Name',
                        prefixIcon: Icon(Icons.badge_outlined),
                        border: OutlineInputBorder(),
                      ),
                      validator: AuthService.validateFullName,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _username,
                      decoration: const InputDecoration(
                        labelText: 'Username',
                        prefixIcon: Icon(Icons.alternate_email_rounded),
                        border: OutlineInputBorder(),
                      ),
                      validator: AuthService.validateUsername,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(
                        labelText: 'Email Address',
                        prefixIcon: Icon(Icons.email_outlined),
                        border: OutlineInputBorder(),
                      ),
                      validator: AuthService.validateEmail,
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _saving ? null : () => _saveProfile(user),
                      icon: const Icon(Icons.save_outlined),
                      label: Text(_saving ? 'Saving...' : 'Save Changes'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            LiquidGlassCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.devices_rounded),
                    title: const Text('Registered Devices & Sessions'),
                    subtitle: const Text(
                      'View active phones & revoke remote device sessions',
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _showRegisteredDevicesDialog,
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.password_rounded),
                    title: const Text('Change Password'),
                    subtitle: const Text('Update your account login password'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _changePasswordDialog(user),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: Icon(
                      Icons.logout_rounded,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: Text(
                      'Logout',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: const Text('End remembered login session'),
                    onTap: _confirmLogout,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
