import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/browser_client.dart';
import 'package:provider/provider.dart';
import 'package:web/web.dart' as web;

import '../auth/auth_state.dart';
import '../auth/clear_url_web.dart';
import '../config.dart';
import '../widgets/mimi_loading.dart';
import '../widgets/mimi_ui.dart';
import 'auth_screen.dart';

/// The account signs in on Mimi's usual origin. Only the server can resume
/// the original agent request, and permission approval stays on its own page.
class AgentSignInScreen extends StatefulWidget {
  const AgentSignInScreen({super.key});

  @override
  State<AgentSignInScreen> createState() => _AgentSignInScreenState();
}

class _AgentSignInScreenState extends State<AgentSignInScreen>
    with WidgetsBindingObserver {
  late final String? _request;
  late bool _choose;
  late final VoidCallback _stopListening;
  String? _error;
  bool _expired = false;
  bool _connecting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _stopListening = listenForEmailSignIn(() {
      if (mounted) context.read<AuthState>().resumeEmailSignIn();
    });
    final fields = Uri.base.queryParameters;
    _request = fields['request'];
    _choose = fields['choose'] == 'true';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed)
      context.read<AuthState>().resumeEmailSignIn();
  }

  @override
  void dispose() {
    _stopListening();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _guest() {
    clearAgentSignInReturn();
    final uri = Config.backend
        .resolve('/oauth/guest-sign-in')
        .replace(queryParameters: {'request': _request!});
    web.window.location.assign(uri.toString());
  }

  Future<void> _resume(String token) async {
    final client = BrowserClient()..withCredentials = true;
    final uri = Config.backend.resolve('/oauth/app-session');
    try {
      final csrf = await client.get(uri).timeout(const Duration(seconds: 15));
      if (csrf.statusCode != 200) throw const FormatException();
      final result = await client
          .post(
            uri,
            headers: {
              'Authorization': 'Bearer $token',
              'X-CSRF-Token': jsonDecode(csrf.body)['csrf'] as String,
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'request': _request}),
          )
          .timeout(const Duration(seconds: 15));
      if (!mounted || context.read<AuthState>().current?.token != token) return;
      if (result.statusCode == 401) {
        await context.read<AuthState>().logout();
        return;
      }
      if (result.statusCode == 400) {
        setState(() => _expired = true);
        return;
      }
      if (result.statusCode != 200) throw const FormatException();
      final path = Uri.parse(jsonDecode(result.body)['return_to'] as String);
      if (path.hasScheme ||
          path.hasAuthority ||
          !const ['/oauth/authorize', '/oauth/connections'].contains(path.path))
        throw const FormatException();
      clearAgentSignInReturn();
      web.window.location.replace(Config.backend.resolveUri(path).toString());
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Mimi couldn’t open the permission review.');
    } finally {
      client.close();
      _connecting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();
    if (auth.isInitializing) return const MimiLoading();
    final session = auth.current;
    if (_request == null ||
        _request!.isEmpty ||
        _expired ||
        auth.isAgentSession) {
      return const MimiScreen(
        title: 'Connect your agent',
        showBack: false,
        body: Center(
          child: Text('Open the connection again from your agent to continue.'),
        ),
      );
    }
    if (session == null) {
      _choose = false;
      return AuthScreen(
        title: 'Sign in to connect your agent',
        subtitle:
            'Use your Mimi account. You’ll review what your agent can do next.',
        onConnectAsGuest: _guest,
      );
    }
    if (!_choose && _error == null) {
      if (!_connecting) {
        _connecting = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _resume(session.token);
        });
      }
      return const MimiLoading();
    }
    return MimiScreen(
      title: 'Connect your agent',
      showBack: false,
      body: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_error != null) Text(_error!),
              MimiPrimaryButton(
                label: _error == null
                    ? 'Continue as ${session.email}'
                    : 'Try again',
                onPressed: () => setState(() {
                  _choose = false;
                  _error = null;
                }),
              ),
              MimiLink(
                label: 'Sign out and use another account',
                onPressed: auth.logout,
              ),
              MimiLink(label: 'Connect as an event guest', onPressed: _guest),
            ],
          ),
        ),
      ),
    );
  }
}
