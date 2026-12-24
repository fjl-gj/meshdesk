/// Conservative, local spelling repair for dictation. Never use fuzzy edits on
/// arbitrary identifiers. A changed transcript must be confirmed before sending.
abstract final class VoiceTerms {
  static final _context = RegExp(
    r'代码|仓库|项目|提交|分支|合并|拉取|推送|构建|编译|打包|程序|应用|测试|部署|开发|依赖|插件|数据库|框架|组件|接口|服务端|客户端|运行|调试|版本|前端|后端|终端|日志|工单|远程|工作区|会话|任务|管理后台|'
    r'\b(?:repo|repository|commit|build|branch|code|tests?|deploy|pull request|project|debug|app|package|rebase|push|merge)\b',
    caseSensitive: false,
  );

  // Full code spans, URLs, file names and options are consumed before terms.
  static final _tokens = RegExp(
    r'`[^`]*(?:`|$)|(?:https?://|www\.)[^\s，。！？；]+|'
    r'(?:--?|[A-Za-z]:[\\/]|[./\\])[A-Za-z0-9_./\\@:=+-]+|'
    r'[A-Za-z0-9_]+(?:[./\\@:-][A-Za-z0-9_./\\@:+-]+)+|'
    r'(?:(?:git\s+hub|(?:type|java)\s+script|vs\s+code|android\s+studio|(?:node|vue)\s+js|(?:postgre|my)\s+sql|mesh\s+desk|chat\s+gpt|flut\s+ter)\b)|[A-Za-z0-9_]+',
    caseSensitive: false,
  );

  static const _canonical = <String, String>{
    'github': 'GitHub',
    'gitlab': 'GitLab',
    'flutter': 'Flutter',
    'meshdesk': 'MeshDesk',
    'codex': 'Codex',
    'vscode': 'VS Code',
    'androidstudio': 'Android Studio',
    'typescript': 'TypeScript',
    'javascript': 'JavaScript',
    'nodejs': 'Node.js',
    'vuejs': 'Vue.js',
    'postgresql': 'PostgreSQL',
    'mysql': 'MySQL',
    'sqlite': 'SQLite',
    'docker': 'Docker',
    'kubernetes': 'Kubernetes',
    'chatgpt': 'ChatGPT',
    'gradle': 'Gradle',
    'python': 'Python',
    'android': 'Android',
    'macos': 'macOS',
    'linux': 'Linux',
    'windows': 'Windows',
    'apk': 'APK',
    'api': 'API',
    'sdk': 'SDK',
    'cli': 'CLI',
  };
  static const _aliases = <String, String>{
    'gith': 'GitHub',
    'githb': 'GitHub',
    'githu': 'GitHub',
    'githup': 'GitHub',
    'gitub': 'GitHub',
    'fltter': 'Flutter',
    'fluter': 'Flutter',
    'fluttter': 'Flutter',
  };
  static final _literal = RegExp(
    r'变量|标识符|函数名|参数名|字段|目录|路径|文件名|分支名|原样|逐字|命名|大小写|命令行|环境变量|密码|密钥|正则|'
    r'\b(?:rename|literal|variable|identifier|filename|git (?:checkout|push|pull|clone|switch|commit)|npm |pip |cd |curl )',
    caseSensitive: false,
  );
  static final _spaces = RegExp(r'[ \t]+');

  static String normalize(String text) {
    if (!_context.hasMatch(text) || _literal.hasMatch(text)) return text;
    return text.replaceAllMapped(_tokens, (m) {
      final raw = m[0]!;
      final word = raw.toLowerCase().replaceAll(_spaces, '');
      final replacement = _canonical[word] ?? _aliases[word];
      if (replacement == null || raw == replacement) return raw;
      if (m.start > 0 && r'$/\@#.:_=-'.contains(text[m.start - 1])) return raw;
      if (m.end < text.length && r'/\@#:_=-('.contains(text[m.end])) return raw;
      return replacement;
    });
  }
}
