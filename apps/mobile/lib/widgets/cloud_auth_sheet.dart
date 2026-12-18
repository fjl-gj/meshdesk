import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/cloud_account_service.dart';
import '../services/official_connector.dart';
import 'gradient_button.dart';

/// Opens the classic MeshDesk monochrome auth bottom sheet.
/// Returns `true` when the user signs in, registers, or resets successfully.
Future<bool> showCloudAuthSheet(
  BuildContext context, {
  String initialMode = 'login',
}) async {
  final p = context.palette;
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: p.surface,
    barrierColor: Colors.black.withValues(alpha: 0.48),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _CloudAuthSheetBody(initialMode: initialMode),
  );
  return result == true;
}

class _CloudAuthSheetBody extends StatefulWidget {
  const _CloudAuthSheetBody({required this.initialMode});
  final String initialMode;

  @override
  State<_CloudAuthSheetBody> createState() => _CloudAuthSheetBodyState();
}

class _CloudAuthSheetBodyState extends State<_CloudAuthSheetBody> {
  final _acct = CloudAccountService.instance;
  final _emailCtrl = TextEditingController();
  final _otpCtrl = TextEditingController();
  final _passCtrl = TextEditingController();

  late String _mode = widget.initialMode;
  bool _busy = false;
  bool _sendingOtp = false;
  bool _obscurePass = true;
  int _cooldown = 0;
  String? _errorMsg;
  String? _infoMsg;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _emailCtrl.dispose();
    _otpCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  void _switchMode(String next) {
    if (_mode == next) return;
    setState(() {
      _mode = next;
      _errorMsg = null;
      _infoMsg = null;
    });
  }

  void _startCooldown(int sec) {
    _timer?.cancel();
    final initial = sec > 0 ? sec : 60;
    setState(() => _cooldown = initial);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_cooldown <= 1) {
        t.cancel();
        setState(() => _cooldown = 0);
      } else {
        setState(() => _cooldown -= 1);
      }
    });
  }

  Future<void> _sendCode() async {
    final email = _emailCtrl.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _errorMsg = S.t('请输入有效的邮箱地址', 'Enter a valid email address'));
      return;
    }
    setState(() {
      _sendingOtp = true;
      _errorMsg = null;
      _infoMsg = null;
    });
    try {
      final sec = await _acct.requestCode(
        email,
        purpose: _mode == 'reset' ? 'reset' : 'register',
      );
      if (!mounted) return;
      _startCooldown(sec);
      setState(() => _infoMsg = S.t('验证码已发送，请查收邮箱', 'Verification code sent to your inbox'));
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMsg = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _sendingOtp = false);
    }
  }

  Future<void> _submit() async {
    final email = _emailCtrl.text.trim();
    final pass = _passCtrl.text;
    final otp = _otpCtrl.text.trim();
    final needOtp = _mode != 'login';
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _errorMsg = S.t('请输入有效的邮箱地址', 'Enter a valid email address'));
      return;
    }
    if (needOtp && otp.length < 4) {
      setState(() => _errorMsg = S.t('请输入 6 位邮箱验证码', 'Enter the 6-digit verification code'));
      return;
    }
    if (pass.isEmpty || (needOtp && pass.length < 8)) {
      setState(() => _errorMsg = needOtp
          ? S.t('密码长度至少 8 位', 'Password must be at least 8 characters')
          : S.t('请输入密码', 'Enter your password'));
      return;
    }
    setState(() {
      _busy = true;
      _errorMsg = null;
      _infoMsg = null;
    });
    try {
      if (_mode == 'register') {
        await _acct.register(email, otp, pass);
      } else if (_mode == 'reset') {
        await _acct.resetPassword(email, otp, pass);
      } else {
        await _acct.login(email, pass);
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMsg = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static const _signupUrl = 'https://account.meshdeskai.com/?mode=signup';
  static const _resetUrl = 'https://account.meshdeskai.com/?mode=reset';

  Future<void> _openWebPortal(String url) async {
    try {
      await OfficialConnector.open(context, url);
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorMsg = S.t('请用浏览器打开 $url', 'Open $url in your browser'));
    }
  }

  InputDecoration _inputDec(
    AppPalette p, {
    required String hint,
    required IconData icon,
    Widget? suffix,
  }) {
    final radius = BorderRadius.circular(11);
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: p.textSecondary, fontSize: 13.5),
      prefixIcon: Icon(icon, size: 17, color: p.textSecondary),
      suffixIcon: suffix,
      isDense: true,
      filled: true,
      fillColor: p.surfaceElevated,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      enabledBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: p.border, width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: p.textPrimary, width: 1.4),
      ),
      counterText: '',
    );
  }

  Widget _buildHeader(AppPalette p) {
    final title = _mode == 'register'
        ? S.t('创建 MeshDesk 账号', 'Create Account')
        : _mode == 'reset'
            ? S.t('重置账号密码', 'Reset Password')
            : S.t('登录 MeshDesk 账号', 'Sign In to MeshDesk');
    final sub = _mode == 'register'
        ? S.t('注册后自动同步加密云直连与多端设备', 'Sync E2EE Cloud Relay and paired devices')
        : _mode == 'reset'
            ? S.t('通过邮箱验证码重设新密码', 'Verify your email to set a new password')
            : S.t('登录后同步加密云直连与多端设备', 'Sign in to sync Cloud Relay and devices');
    return Column(
      children: [
        Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: p.border,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                onPressed: _busy ? null : () => Navigator.of(context).pop(false),
                icon: Icon(LucideIcons.x, size: 18, color: p.textSecondary),
                visualDensity: VisualDensity.compact,
                tooltip: S.t('关闭', 'Close'),
              ),
            ),
          ],
        ),
        const BrandLogoMark(size: 40),
        const SizedBox(height: 10),
        Text(
          title,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: p.textPrimary,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          sub,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: p.textSecondary),
        ),
      ],
    );
  }

  Widget _buildBanner(AppPalette p, String text, {required bool isError}) {
    final fg = isError ? p.danger : p.onlineGreen;
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: fg.withValues(alpha: 0.28)),
      ),
      child: Row(
        children: [
          Icon(
            isError ? LucideIcons.circleAlert : LucideIcons.circleCheck,
            size: 15,
            color: fg,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, color: fg, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final needOtp = _mode != 'login';
    final primaryBg = isDark ? const Color(0xFFFAFAFA) : const Color(0xFF14191F);
    final primaryFg = isDark ? const Color(0xFF09090B) : Colors.white;
    final btnLabel = _mode == 'register'
        ? S.t('创建账号并登录', 'Create Account')
        : _mode == 'reset'
            ? S.t('重置并登录', 'Reset & Sign In')
            : S.t('登录', 'Sign In');

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          6,
          20,
          MediaQuery.of(context).viewInsets.bottom + 18,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(p),
            const SizedBox(height: 16),
            TextField(
              controller: _emailCtrl,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              style: TextStyle(fontSize: 14.5, color: p.textPrimary),
              decoration: _inputDec(
                p,
                hint: S.t('邮箱地址', 'Email address'),
                icon: LucideIcons.mail,
              ),
            ),
            if (needOtp) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _otpCtrl,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      maxLength: 6,
                      style: TextStyle(
                        fontSize: 14.5,
                        color: p.textPrimary,
                        fontFamily: AppTheme.monoFamily,
                      ),
                      decoration: _inputDec(
                        p,
                        hint: S.t('6 位验证码', '6-digit code'),
                        icon: LucideIcons.shieldCheck,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    height: 48,
                    child: OutlinedButton(
                      onPressed: (_sendingOtp || _cooldown > 0) ? null : _sendCode,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: p.textPrimary,
                        side: BorderSide(color: p.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      child: Text(
                        _sendingOtp
                            ? S.t('发送中...', 'Sending...')
                            : _cooldown > 0
                                ? '${_cooldown}s'
                                : S.t('获取验证码', 'Send Code'),
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _passCtrl,
              obscureText: _obscurePass,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) {
                if (!_busy) _submit();
              },
              style: TextStyle(fontSize: 14.5, color: p.textPrimary),
              decoration: _inputDec(
                p,
                hint: needOtp
                    ? S.t('设置密码（至少 8 位）', 'New password (8+ chars)')
                    : S.t('输入密码', 'Password'),
                icon: LucideIcons.lock,
                suffix: IconButton(
                  onPressed: () => setState(() => _obscurePass = !_obscurePass),
                  icon: Icon(
                    _obscurePass ? LucideIcons.eyeOff : LucideIcons.eye,
                    size: 18,
                    color: p.textSecondary,
                  ),
                ),
              ),
            ),
            if (!needOtp)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _busy ? null : () => _openWebPortal(_resetUrl),
                  style: TextButton.styleFrom(
                    foregroundColor: p.textSecondary,
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    S.t('忘记密码 ↗', 'Forgot password ↗'),
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                ),
              )
            else
              const SizedBox(height: 6),
            if (_errorMsg != null) _buildBanner(p, _errorMsg!, isError: true),
            if (_infoMsg != null) _buildBanner(p, _infoMsg!, isError: false),
            const SizedBox(height: 12),
            SizedBox(
              height: 44,
              child: ElevatedButton(
                onPressed: _busy ? null : _submit,
                style: ElevatedButton.styleFrom(
                  backgroundColor: primaryBg,
                  foregroundColor: primaryFg,
                  disabledBackgroundColor: primaryBg.withValues(alpha: 0.5),
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                child: _busy
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: primaryFg,
                        ),
                      )
                    : Text(
                        btnLabel,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  needOtp
                      ? S.t('已有账号？', 'Already have an account?')
                      : S.t('还没有账号？', "Don't have an account?"),
                  style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => needOtp
                          ? _switchMode('login')
                          : _openWebPortal(_signupUrl),
                  style: TextButton.styleFrom(
                    foregroundColor: p.textPrimary,
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    needOtp
                        ? S.t('返回登录', 'Sign In')
                        : S.t('网页注册 ↗', 'Sign Up ↗'),
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
