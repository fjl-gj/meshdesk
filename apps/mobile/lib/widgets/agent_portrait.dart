import 'package:material_ui/material_ui.dart';

/// Community personifications. Never use this mapping for routing, provider
/// identity, model selection or permissions.
enum AgentPersona {
  dragon(30, 7),
  whale(636, 7),
  star(30, 621),
  daisy(636, 621);

  const AgentPersona(this.left, this.top);
  final double left;
  final double top;

  static AgentPersona? forAgent(String id, {String model = ''}) {
    switch (id.trim().toLowerCase()) {
      case 'openai':
      case 'chatgpt':
      case 'codex':
        return dragon;
      case 'dsh':
      case 'deepseek':
        return whale;
      case 'gemini':
        return star;
      case 'claude':
      case 'anthropic':
        return daisy;
      case 'antigravity':
      case 'opencode':
      case 'workbuddy':
        // A multi-model client is not itself Gemini, Claude, etc. Only
        // illustrate explicitly identified model families.
        final name = model.trim().toLowerCase().split('/').last;
        return switch (name.split(RegExp(r'[-_ :]+')).first) {
          'gpt' || 'chatgpt' || 'codex' => dragon,
          'deepseek' => whale,
          'gemini' => star,
          'claude' => daisy,
          _ => null,
        };
      default:
        return null;
    }
  }
}

/// A single shared decode. The bottom of each portrait meets a real control
/// or the bottom edge of a running task, without creating a new hit target.
class AgentPortrait extends StatelessWidget {
  const AgentPortrait({super.key, required this.persona, required this.size});

  final AgentPersona persona;
  final double size;
  static const asset = 'assets/images/agent_portraits.png';
  static const cacheWidth = 896;
  static const _cell = 592.0;
  static const _sheet = 1254.0;

  @override
  Widget build(BuildContext context) {
    final scale = size / _cell;
    return IgnorePointer(
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: -persona.left * scale,
              top: -persona.top * scale,
              width: _sheet * scale,
              height: _sheet * scale,
              child: Image.asset(
                asset,
                cacheWidth: cacheWidth,
                filterQuality: FilterQuality.medium,
                excludeFromSemantics: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
