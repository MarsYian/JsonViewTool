import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() {
  runApp(const JsonViewToolApp());
}

enum SearchScope { all, keyPath, value }

const _surface = Color(0xFFF7F2E8);
const _panel = Color(0xFFFFFBF4);
const _ink = Color(0xFF1F2933);
const _muted = Color(0xFF6B7280);
const _accent = Color(0xFF28536B);
const _accentSoft = Color(0xFFE3EEF4);
const _highlight = Color(0xFFF3C969);
const _dropZone = Color(0xFFEFF7F6);

const _nodeColors = <String, Color>{
  'root': Color(0xFF111827),
  'object': Color(0xFF0B5CAD),
  'array': Color(0xFF0F766E),
  'string': Color(0xFFA23B1E),
  'number': Color(0xFF7C3AED),
  'boolean': Color(0xFF00875A),
  'null': Color(0xFF9C6B00),
};

const _jsonStyles = <String, TextStyle>{
  'base': TextStyle(fontSize: 14, height: 1.55, color: _ink, fontFamily: 'Cascadia Code'),
  'punct': TextStyle(fontSize: 14, height: 1.55, color: _muted, fontFamily: 'Cascadia Code'),
  'key': TextStyle(fontSize: 14, height: 1.55, color: Color(0xFF0B5CAD), fontFamily: 'Cascadia Code'),
  'string': TextStyle(fontSize: 14, height: 1.55, color: Color(0xFFA23B1E), fontFamily: 'Cascadia Code'),
  'number': TextStyle(fontSize: 14, height: 1.55, color: Color(0xFF7C3AED), fontFamily: 'Cascadia Code'),
  'boolean': TextStyle(fontSize: 14, height: 1.55, color: Color(0xFF00875A), fontFamily: 'Cascadia Code'),
  'null': TextStyle(fontSize: 14, height: 1.55, color: Color(0xFF9C6B00), fontFamily: 'Cascadia Code'),
};

class ModuleNode {
  const ModuleNode({
    required this.name,
    required this.path,
    required this.parentPath,
    required this.value,
    required this.nodeType,
    required this.children,
  });

  final String name;
  final String path;
  final String? parentPath;
  final dynamic value;
  final String nodeType;
  final List<ModuleNode> children;

  bool get isLeaf => children.isEmpty;

  String get label => path == 'root' ? 'ROOT' : name;

  String get valuePreview {
    if (value is Map<String, dynamic>) return '${children.length} 个字段';
    if (value is List<dynamic>) return '${children.length} 个元素';
    if (value == null) return 'null';
    final text = value.toString().replaceAll('\n', ' ');
    return text.length > 42 ? '${text.substring(0, 42)}...' : text;
  }
}

class ParsedJsonDocument {
  const ParsedJsonDocument({
    required this.root,
    required this.flatNodes,
    required this.nodeLookup,
  });

  final ModuleNode root;
  final List<ModuleNode> flatNodes;
  final Map<String, ModuleNode> nodeLookup;
}

String inferNodeType(dynamic value) {
  if (value is Map<String, dynamic>) return 'object';
  if (value is List<dynamic>) return 'array';
  if (value == null) return 'null';
  if (value is bool) return 'boolean';
  if (value is num) return 'number';
  return 'string';
}

String formatJsonValue(dynamic value) => const JsonEncoder.withIndent('  ').convert(value);

ModuleNode buildModuleTree(
  dynamic value, {
  String name = 'root',
  String path = 'root',
  String? parentPath,
}) {
  final nodeType = path == 'root' ? 'root' : inferNodeType(value);
  final children = <ModuleNode>[];

  if (value is Map<String, dynamic>) {
    value.forEach((key, childValue) {
      children.add(
        buildModuleTree(
          childValue,
          name: key,
          path: '$path.$key',
          parentPath: path,
        ),
      );
    });
  } else if (value is List<dynamic>) {
    for (var index = 0; index < value.length; index++) {
      children.add(
        buildModuleTree(
          value[index],
          name: '[$index]',
          path: '$path[$index]',
          parentPath: path,
        ),
      );
    }
  }

  return ModuleNode(
    name: name,
    path: path,
    parentPath: parentPath,
    value: value,
    nodeType: nodeType,
    children: children,
  );
}

List<ModuleNode> flattenModuleTree(ModuleNode node) {
  final nodes = <ModuleNode>[node];
  for (final child in node.children) {
    nodes.addAll(flattenModuleTree(child));
  }
  return nodes;
}

class JsonViewToolApp extends StatelessWidget {
  const JsonViewToolApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: _accent,
      brightness: Brightness.light,
      primary: _accent,
      surface: _panel,
    );

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'JsonViewTool',
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: _surface,
        useMaterial3: true,
        fontFamily: 'Microsoft YaHei UI',
        textTheme: ThemeData.light().textTheme.apply(bodyColor: _ink, displayColor: _ink),
      ),
      home: const JsonWorkbench(),
    );
  }
}

class JsonWorkbench extends StatefulWidget {
  const JsonWorkbench({super.key});

  @override
  State<JsonWorkbench> createState() => _JsonWorkbenchState();
}

class _JsonWorkbenchState extends State<JsonWorkbench> {
  static const MethodChannel _nativeChannel = MethodChannel('json_tool/native');

  final TextEditingController _searchController = TextEditingController();
  final ScrollController _detailVerticalController = ScrollController();
  final ScrollController _detailHorizontalController = ScrollController();
  final ScrollController _resultsScrollController = ScrollController();
  final ScrollController _treeScrollController = ScrollController();
  final ScrollController _leftPanelScrollController = ScrollController();
  Timer? _searchDebounce;
  double _searchPanelHeight = 228;
  final Map<String, GlobalKey> _treeItemKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _resultItemKeys = <String, GlobalKey>{};

  ParsedJsonDocument? _document;
  String? _currentFilePath;
  String? _errorMessage;
  String _status = '准备就绪';
  String _selectedPath = 'root';
  SearchScope _searchScope = SearchScope.all;
  bool _leafOnly = false;
  bool _loading = false;
  bool _showSearchPanel = false;
  List<String> _searchResults = <String>[];
  int _searchResultIndex = -1;
  Set<String> _expandedPaths = <String>{'root'};
  Set<String> _matchPaths = <String>{};
  Set<String> _visiblePaths = <String>{};
  Map<String, String> _searchAllIndex = <String, String>{};
  Map<String, String> _searchKeyPathIndex = <String, String>{};
  Map<String, String> _searchValueIndex = <String, String>{};

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _detailVerticalController.dispose();
    _detailHorizontalController.dispose();
    _resultsScrollController.dispose();
    _treeScrollController.dispose();
    _leftPanelScrollController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _nativeChannel.setMethodCallHandler(_handleNativeMethodCall);
  }

  Future<void> _openFile() async {
    final path = await _nativeChannel.invokeMethod<String>('pickFile');
    if (path == null || path.isEmpty) return;
    await _loadFile(path);
  }

  Future<void> _handleNativeMethodCall(MethodCall call) async {
    if (call.method != 'fileDropped') return;
    final path = call.arguments as String?;
    if (path == null || path.isEmpty) return;
    await _loadFile(path);
  }

  Future<void> _loadFile(String path) async {
    setState(() {
      _loading = true;
      _errorMessage = null;
      _status = '正在读取文件...';
    });

    try {
      final bytes = await File(path).readAsBytes();
      var text = _decodeText(bytes);
      if (text.startsWith('\uFEFF')) {
        text = text.substring(1);
      }
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic> && decoded is! List<dynamic>) {
        throw const FormatException('顶层 JSON 必须是对象或数组');
      }

      final rootNode = buildModuleTree(decoded);
      final flatNodes = flattenModuleTree(rootNode);
      final lookup = {for (final node in flatNodes) node.path: node};

      _document = ParsedJsonDocument(root: rootNode, flatNodes: flatNodes, nodeLookup: lookup);
      _currentFilePath = path;
      _selectedPath = 'root';
      _expandedPaths = <String>{'root'};
      _buildSearchIndexes(flatNodes);
      _recomputeSearch();

      setState(() {
        _status = 'JSON 解析成功，共载入 ${flatNodes.length} 个模块';
      });
    } catch (error) {
      setState(() {
        _document = null;
        _currentFilePath = path;
        _selectedPath = 'root';
        _searchResults = <String>[];
        _searchResultIndex = -1;
        _matchPaths = <String>{};
        _visiblePaths = <String>{};
        _errorMessage = error.toString();
        _status = '解析失败，请确认文件内容是合法 JSON';
      });
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  void _buildSearchIndexes(List<ModuleNode> nodes) {
    _searchAllIndex = <String, String>{};
    _searchKeyPathIndex = <String, String>{};
    _searchValueIndex = <String, String>{};
    for (final node in nodes) {
      final keyPath = '${node.name} ${node.path}'.toLowerCase();
      final valueText = formatJsonValue(node.value).toLowerCase();
      _searchKeyPathIndex[node.path] = keyPath;
      _searchValueIndex[node.path] = valueText;
      _searchAllIndex[node.path] = '$keyPath $valueText';
    }
  }

  void _onSearchChanged(String _) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 160), _recomputeSearch);
  }

  void _recomputeSearch() {
    final doc = _document;
    if (doc == null) {
      setState(() {});
      return;
    }

    final query = _searchController.text.trim().toLowerCase();
    final matches = <String>[];
    final matchSet = <String>{};
    final visible = <String>{'root'};

    if (query.isNotEmpty) {
      for (final node in doc.flatNodes) {
        if (_leafOnly && !node.isLeaf) continue;
        final source = switch (_searchScope) {
          SearchScope.all => _searchAllIndex[node.path] ?? '',
          SearchScope.keyPath => _searchKeyPathIndex[node.path] ?? '',
          SearchScope.value => _searchValueIndex[node.path] ?? '',
        };
        if (!source.contains(query)) continue;
        matches.add(node.path);
        matchSet.add(node.path);
        var cursor = node;
        visible.add(cursor.path);
        while (cursor.parentPath != null) {
          visible.add(cursor.parentPath!);
          cursor = doc.nodeLookup[cursor.parentPath!]!;
          _expandedPaths.add(cursor.path);
        }
      }
    } else {
      visible.addAll(doc.nodeLookup.keys);
    }

    if (_selectedPath != 'root' && !visible.contains(_selectedPath)) {
      _selectedPath = matches.isNotEmpty ? matches.first : 'root';
    }

    if (matches.isEmpty) {
      _searchResultIndex = -1;
    } else {
      final currentIndex = matches.indexOf(_selectedPath);
      _searchResultIndex = currentIndex >= 0 ? currentIndex : 0;
      _selectedPath = matches[_searchResultIndex];
      _expandToPath(_selectedPath);
    }

    setState(() {
      _searchResults = matches;
      _matchPaths = matchSet;
      _visiblePaths = visible;
      _status = query.isEmpty
          ? '显示完整模块树'
          : (matches.isEmpty ? '没有搜索到匹配模块' : '找到 ${matches.length} 个匹配模块');
    });
  }

  void _expandToPath(String path) {
    final doc = _document;
    if (doc == null) return;
    var cursor = doc.nodeLookup[path];
    while (cursor != null) {
      _expandedPaths.add(cursor.path);
      cursor = cursor.parentPath == null ? null : doc.nodeLookup[cursor.parentPath!];
    }
  }

  void _collapseAll() {
    setState(() {
      _expandedPaths = <String>{'root'};
      _status = '已全部折叠，可重新展开查看';
    });
  }

  void _selectPath(String path, {bool expandAncestors = true}) {
    setState(() {
      _selectedPath = path;
      if (expandAncestors) {
        _expandToPath(path);
      }
      final index = _searchResults.indexOf(path);
      if (index >= 0) {
        _searchResultIndex = index;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollSelectionIntoView();
    });
  }

  GlobalKey _itemKeyFor(Map<String, GlobalKey> store, String path) {
    return store.putIfAbsent(path, GlobalKey.new);
  }

  void _scrollSelectionIntoView() {
    final treeContext = _treeItemKeys[_selectedPath]?.currentContext;
    if (treeContext != null) {
      Scrollable.ensureVisible(
        treeContext,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        alignment: 0.18,
      );
    }

    final resultContext = _resultItemKeys[_selectedPath]?.currentContext;
    if (resultContext != null) {
      Scrollable.ensureVisible(
        resultContext,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        alignment: 0.2,
      );
    }
  }

  void _navigateSearch(int delta) {
    if (_searchResults.isEmpty) return;
    final nextIndex = (_searchResultIndex + delta) % _searchResults.length;
    final normalized = nextIndex < 0 ? _searchResults.length - 1 : nextIndex;
    _selectPath(_searchResults[normalized]);
  }

  void _clearSearch() {
    _searchController.clear();
    _recomputeSearch();
  }

  void _copyCurrentPath() {
    final path = _selectedNode?.path;
    if (path == null) return;
    Clipboard.setData(ClipboardData(text: path));
    setState(() {
      _status = '已复制模块路径';
    });
  }

  void _copyCurrentValue() {
    final node = _selectedNode;
    if (node == null) return;
    Clipboard.setData(ClipboardData(text: formatJsonValue(node.value)));
    setState(() {
      _status = '已复制当前模块内容';
    });
  }

  String _decodeText(List<int> bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes);
    }
  }

  ModuleNode? get _selectedNode => _document?.nodeLookup[_selectedPath] ?? _document?.root;

  @override
  Widget build(BuildContext context) {
    final node = _selectedNode;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFFF8F3E9), Color(0xFFF1E7D6)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: SafeArea(
          child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    children: [
                      _buildTopBar(context),
                      const SizedBox(height: 16),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final leftPanelWidth = constraints.maxWidth >= 1500
                                ? 520.0
                                : (constraints.maxWidth >= 1280 ? 480.0 : 430.0);
                            return Row(
                              children: [
                                SizedBox(
                                  width: leftPanelWidth,
                                  child: _buildLeftPanel(),
                                ),
                                const SizedBox(width: 16),
                                Expanded(child: _buildDetailPanel(node)),
                              ],
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 12),
                      _buildStatusBar(),
                    ],
                  ),
                ),
                if (_loading)
                  Positioned.fill(
                    child: Container(
                      color: Colors.white.withValues(alpha: 0.55),
                      child: const Center(child: CircularProgressIndicator()),
                    ),
                  ),
              ],
            ),
        ),
      ),
    );
  }



  Widget _buildTopBar(BuildContext context) {
    final actions = [
      FilledButton.icon(onPressed: _openFile, icon: const Icon(Icons.folder_open_rounded), label: const Text('\u6253\u5f00\u6587\u4ef6')),
      OutlinedButton.icon(
        onPressed: () => setState(() => _showSearchPanel = !_showSearchPanel),
        icon: Icon(_showSearchPanel ? Icons.search_off_rounded : Icons.search_rounded),
        label: Text(_showSearchPanel ? '\u6536\u8d77\u641c\u7d22' : '\u5c55\u5f00\u641c\u7d22'),
      ),
      OutlinedButton.icon(onPressed: _collapseAll, icon: const Icon(Icons.unfold_less_rounded), label: const Text('\u5168\u90e8\u6298\u53e0')),
      OutlinedButton.icon(onPressed: _copyCurrentPath, icon: const Icon(Icons.route_rounded), label: const Text('\u590d\u5236\u8def\u5f84')),
      OutlinedButton.icon(onPressed: _copyCurrentValue, icon: const Icon(Icons.copy_all_rounded), label: const Text('\u590d\u5236\u5f53\u524d\u503c')),
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
      decoration: _panelDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: _accent,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: const [BoxShadow(color: Color(0x1A28536B), blurRadius: 22, offset: Offset(0, 10))],
                ),
                child: const Icon(Icons.data_object_rounded, color: Colors.white, size: 28),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'JSON \u6a21\u5757\u6d4f\u89c8\u5668',
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '\u66f4\u8f7b\u3001\u66f4\u6e05\u6670\u5730\u6d4f\u89c8\u8d85\u957f JSON\u3002\u652f\u6301\u62d6\u62fd\u6253\u5f00\u3001\u6a21\u5757\u641c\u7d22\u3001\u5c42\u7ea7\u5c55\u5f00\u548c\u53ef\u590d\u5236\u8be6\u60c5\u3002',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: _muted, height: 1.45),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < actions.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  actions[i],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }



  Widget _buildLeftPanel() {
    return Column(
      children: [
        _buildDropZone(),
        const SizedBox(height: 12),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (!_showSearchPanel) {
                return _buildTreePanel();
              }

              const splitterHeight = 28.0;
              const minSearchHeight = 196.0;
              const minTreeHeight = 220.0;
              final maxSearchHeight = constraints.maxHeight - minTreeHeight - splitterHeight;
              final effectiveMaxSearchHeight = maxSearchHeight <= minSearchHeight ? minSearchHeight : maxSearchHeight;
              final clampedSearchHeight = _searchPanelHeight.clamp(minSearchHeight, effectiveMaxSearchHeight);

              return Column(
                children: [
                  SizedBox(
                    height: clampedSearchHeight,
                    child: _buildSearchPanel(),
                  ),
                  _buildLeftSplitter(
                    minSearchHeight: minSearchHeight,
                    maxSearchHeight: effectiveMaxSearchHeight,
                  ),
                  Expanded(child: _buildTreePanel()),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildLeftSplitter({required double minSearchHeight, required double maxSearchHeight}) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeRow,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: (details) {
          setState(() {
            _searchPanelHeight = (_searchPanelHeight + details.delta.dy).clamp(
              minSearchHeight,
              maxSearchHeight,
            );
          });
        },
        child: Container(
          height: 28,
          margin: const EdgeInsets.symmetric(vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0xFFF3E9D8),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE2D3BA)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: const [
              Icon(Icons.drag_handle_rounded, size: 18, color: _muted),
              SizedBox(width: 6),
              Text(
                '拖动调整搜索与模块树高度',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _muted),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDropZone() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: _panelDecoration(background: _dropZone),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
            child: const Icon(Icons.upload_file_rounded, color: _accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('拖拽文件到这里', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(
                  _currentFilePath == null ? '支持 .json / .ffd / .txt，也可以直接拖进窗口' : _currentFilePath!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchPanel() {
    final hasQuery = _searchController.text.trim().isNotEmpty;

    return ScrollConfiguration(
      behavior: const MaterialScrollBehavior().copyWith(scrollbars: false),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: _panelDecoration(),
        child: SingleChildScrollView(
          primary: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: _SectionTitle(title: '\u6a21\u5757\u641c\u7d22', subtitle: '\u4e0d\u641c\u7d22\u65f6\u4e5f\u4f1a\u5b8c\u6574\u663e\u793a\u6a21\u5757\u6811'),
                  ),
                  if (_document != null) _InfoChip(label: '\u6a21\u5757 ${_document!.flatNodes.length}', color: _accent),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _searchController,
                onChanged: _onSearchChanged,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '\u641c\u7d22 key\u3001\u8def\u5f84\u6216\u503c',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _searchController.text.isEmpty
                      ? null
                      : IconButton(onPressed: _clearSearch, icon: const Icon(Icons.close_rounded)),
                  filled: true,
                  fillColor: const Color(0xFFF8F5EF),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: SegmentedButton<SearchScope>(
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      segments: const [
                        ButtonSegment<SearchScope>(value: SearchScope.all, label: Text('\u5168\u90e8')),
                        ButtonSegment<SearchScope>(value: SearchScope.keyPath, label: Text('Key/\u8def\u5f84')),
                        ButtonSegment<SearchScope>(value: SearchScope.value, label: Text('\u503c')),
                      ],
                      selected: <SearchScope>{_searchScope},
                      onSelectionChanged: (selection) {
                        setState(() => _searchScope = selection.first);
                        _recomputeSearch();
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    selected: _leafOnly,
                    label: const Text('\u4ec5\u53f6\u5b50\u8282\u70b9'),
                    onSelected: (value) {
                      setState(() => _leafOnly = value);
                      _recomputeSearch();
                    },
                  ),
                  const Spacer(),
                  Text(
                    hasQuery
                        ? (_searchResults.isEmpty ? '0 / 0' : '${_searchResultIndex + 1} / ${_searchResults.length}')
                        : '\u672a\u641c\u7d22',
                    style: const TextStyle(color: _muted, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _searchResults.isEmpty ? null : () => _navigateSearch(-1),
                      icon: const Icon(Icons.keyboard_arrow_up_rounded),
                      label: const Text('\u4e0a\u4e00\u4e2a'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _searchResults.isEmpty ? null : () => _navigateSearch(1),
                      icon: const Icon(Icons.keyboard_arrow_down_rounded),
                      label: const Text('\u4e0b\u4e00\u4e2a'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: hasQuery ? 150 : 84,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 160),
                  child: hasQuery
                      ? SizedBox(
                          key: const ValueKey('results'),
                          width: double.infinity,
                          child: _searchResults.isEmpty ? _buildSearchSummary() : _buildResultsList(),
                        )
                      : SizedBox(
                          key: const ValueKey('summary'),
                          width: double.infinity,
                          child: _buildSearchSummary(),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchSummary() {
    final totalCount = _document?.flatNodes.length ?? 0;
    final visibleCount = _searchController.text.trim().isEmpty
        ? totalCount
        : (_document?.flatNodes.where((node) => _visiblePaths.contains(node.path)).length ?? 0);
    final hasQuery = _searchController.text.trim().isNotEmpty;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F5EF),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE8DECE)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            hasQuery ? '\u5f53\u524d\u663e\u793a ${_searchResults.length} \u4e2a\u5339\u914d\u7ed3\u679c' : '\u5f53\u524d\u672a\u542f\u7528\u641c\u7d22\uff0c\u5de6\u4fa7\u6a21\u5757\u6811\u5b8c\u6574\u663e\u793a',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            '\u6a21\u5757\u603b\u6570 $totalCount  \u00b7  \u5f53\u524d\u53ef\u89c1 $visibleCount',
            style: const TextStyle(color: _muted, fontSize: 12.5),
          ),
        ],
      ),
    );
  }

  Widget _buildResultsList() {
    return _ExternalScrollbarViewport(
      controller: _resultsScrollController,
      axis: Axis.vertical,
      child: ListView.separated(
        controller: _resultsScrollController,
        itemCount: _searchResults.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final path = _searchResults[index];
          final node = _document!.nodeLookup[path]!;
          final selected = path == _selectedPath;
          return InkWell(
            key: _itemKeyFor(_resultItemKeys, path),
            onTap: () => _selectPath(path),
            borderRadius: BorderRadius.circular(14),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: selected ? _accentSoft : const Color(0xFFF8F5EF),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: selected ? _accent : Colors.transparent),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _TypeDot(color: _nodeColors[node.nodeType] ?? _accent),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(node.name == 'root' ? 'ROOT' : node.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 3),
                        Text(path, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: _muted)),
                        const SizedBox(height: 4),
                        Text(node.valuePreview, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTreePanel() {
    final totalCount = _document?.flatNodes.length ?? 0;
    final visibleCount = _searchController.text.trim().isEmpty
        ? totalCount
        : (_document?.flatNodes.where((node) => _visiblePaths.contains(node.path)).length ?? 0);

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: _panelDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: _SectionTitle(title: 'JSON \u6a21\u5757\u6811', subtitle: '\u70b9\u9009\u8282\u70b9\u67e5\u770b\u53f3\u4fa7\u8be6\u7ec6\u5185\u5bb9'),
              ),
              _InfoChip(label: '\u663e\u793a $visibleCount', color: _accent),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _document == null
                ? _buildEmptyHint(_errorMessage ?? '先打开一个 JSON 文件')
                : ScrollConfiguration(
                    behavior: const MaterialScrollBehavior().copyWith(scrollbars: false),
                    child: _ExternalScrollbarViewport(
                      controller: _treeScrollController,
                      axis: Axis.vertical,
                      child: SingleChildScrollView(
                        controller: _treeScrollController,
                        primary: false,
                        child: Container(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8F5EF),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: const Color(0xFFE8DECE)),
                        ),
                        child: _buildTreeNode(_document!.root, depth: 0),
                        ),
                      ),
                    ),
                  ),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFF8F5EF),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFE8DECE)),
            ),
            child: Row(
              children: [
                const Icon(Icons.account_tree_rounded, size: 18, color: _accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '\u6a21\u5757\u603b\u6570 $totalCount  \u00b7  \u5f53\u524d\u53ef\u89c1 $visibleCount',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTreeNode(ModuleNode node, {required int depth}) {
    if (_document != null && _searchController.text.trim().isNotEmpty && !_visiblePaths.contains(node.path)) {
      return const SizedBox.shrink();
    }

    final isExpanded = _expandedPaths.contains(node.path);
    final isSelected = _selectedPath == node.path;
    final isMatched = _matchPaths.contains(node.path);
    final children = node.children
        .where((child) => _searchController.text.trim().isEmpty || _visiblePaths.contains(child.path))
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          key: _itemKeyFor(_treeItemKeys, node.path),
          onTap: () {
            final shouldExpand = node.children.isNotEmpty && !isExpanded;
            if (node.children.isNotEmpty) {
              setState(() {
                if (isExpanded) {
                  _expandedPaths.remove(node.path);
                } else {
                  _expandedPaths.add(node.path);
                }
              });
            }
            _selectPath(node.path, expandAncestors: node.children.isEmpty || shouldExpand);
          },
          borderRadius: BorderRadius.circular(14),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            margin: EdgeInsets.only(left: depth * 14.0, bottom: 5),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: isSelected
                  ? _accentSoft
                  : (isMatched ? const Color(0xFFFFF1C6) : Colors.transparent),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: isSelected ? _accent : Colors.transparent),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 26,
                  child: node.children.isEmpty
                      ? Icon(Icons.circle, size: 8, color: _nodeColors[node.nodeType] ?? _accent)
                      : Icon(
                          isExpanded ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_right_rounded,
                          color: _muted,
                        ),
                ),
                _TypeDot(color: _nodeColors[node.nodeType] ?? _accent),
                const SizedBox(width: 10),
                Expanded(
                  child: RichText(
                    text: TextSpan(
                      children: _highlightedSegments(
                        node.label,
                        _searchController.text.trim(),
                        const TextStyle(fontSize: 15, height: 1.25, fontWeight: FontWeight.w700, color: _ink),
                      ),
                    ),
                  ),
                ),
              ],
            ),
        ),
        ),
        if (node.children.isNotEmpty && isExpanded)
          ...children.map((child) => _buildTreeNode(child, depth: depth + 1)),
      ],
    );
  }


  Widget _buildDetailPanel(ModuleNode? node) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: _panelDecoration(),
      child: node == null
          ? _buildEmptyHint(_errorMessage ?? '\u53f3\u4fa7\u4f1a\u663e\u793a\u4f60\u5f53\u524d\u9009\u4e2d\u7684\u6a21\u5757\u5185\u5bb9')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = constraints.maxWidth < 780;
                    final chips = Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _InfoChip(label: node.nodeType.toUpperCase(), color: _nodeColors[node.nodeType] ?? _accent),
                        _InfoChip(label: node.isLeaf ? '\u53f6\u5b50\u8282\u70b9' : '${node.children.length} \u4e2a\u5b50\u6a21\u5757', color: _accent),
                      ],
                    );

                    if (compact) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const _SectionTitle(title: '\u6a21\u5757\u8be6\u60c5', subtitle: '\u652f\u6301\u6846\u9009\u5e76\u76f4\u63a5 Ctrl+C \u590d\u5236'),
                          const SizedBox(height: 10),
                          SelectableText(
                            node.path,
                            style: const TextStyle(fontSize: 13, color: _muted, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 12),
                          chips,
                        ],
                      );
                    }

                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const _SectionTitle(title: '\u6a21\u5757\u8be6\u60c5', subtitle: '\u652f\u6301\u6846\u9009\u5e76\u76f4\u63a5 Ctrl+C \u590d\u5236'),
                              const SizedBox(height: 10),
                              SelectableText(
                                node.path,
                                style: const TextStyle(fontSize: 13, color: _muted, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        chips,
                      ],
                    );
                  },
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      const verticalTrackWidth = 10.0;
                      const horizontalTrackHeight = 10.0;
                      const trackGap = 6.0;
                      const contentPadding = EdgeInsets.fromLTRB(20, 20, 20, 24);
                      final targetWidth = constraints.maxWidth < 960 ? 960.0 : constraints.maxWidth;
                      return ScrollConfiguration(
                        behavior: const MaterialScrollBehavior().copyWith(scrollbars: false),
                        child: Stack(
                          children: [
                            Positioned.fill(
                              right: verticalTrackWidth + trackGap,
                              bottom: horizontalTrackHeight + trackGap,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFFDF8),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: const Color(0xFFE8DECE)),
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(20),
                                  child: Padding(
                                    padding: contentPadding,
                                    child: LayoutBuilder(
                                      builder: (context, innerConstraints) {
                                        return SingleChildScrollView(
                                          controller: _detailVerticalController,
                                          primary: false,
                                          child: SingleChildScrollView(
                                            controller: _detailHorizontalController,
                                            primary: false,
                                            scrollDirection: Axis.horizontal,
                                            child: ConstrainedBox(
                                              constraints: BoxConstraints(
                                                minWidth: targetWidth - contentPadding.horizontal - verticalTrackWidth - trackGap,
                                                minHeight: innerConstraints.maxHeight,
                                              ),
                                              child: SelectionArea(
                                                child: RichText(
                                                  text: TextSpan(
                                                    style: _jsonStyles['base'],
                                                    children: _buildJsonSpans(node.value, _searchController.text.trim()),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Positioned(
                              top: 0,
                              right: 0,
                              bottom: horizontalTrackHeight + trackGap,
                              width: verticalTrackWidth,
                              child: LayoutBuilder(
                                builder: (context, trackConstraints) => _ExternalScrollbarTrack(
                                  controller: _detailVerticalController,
                                  axis: Axis.vertical,
                                  size: trackConstraints.biggest,
                                ),
                              ),
                            ),
                            Positioned(
                              left: 0,
                              right: verticalTrackWidth + trackGap,
                              bottom: 0,
                              height: horizontalTrackHeight,
                              child: LayoutBuilder(
                                builder: (context, trackConstraints) => _ExternalScrollbarTrack(
                                  controller: _detailHorizontalController,
                                  axis: Axis.horizontal,
                                  size: trackConstraints.biggest,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }


  Widget _buildStatusBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: _panelDecoration(background: const Color(0xFFFBF7EF), radius: 18),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 860;
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.info_outline_rounded, color: _accent, size: 18),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _status,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
                if (_currentFilePath != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _currentFilePath!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _muted),
                  ),
                ],
              ],
            );
          }

          return Row(
            children: [
              const Icon(Icons.info_outline_rounded, color: _accent, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _status,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (_currentFilePath != null)
                Flexible(
                  child: Text(
                    _currentFilePath!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: const TextStyle(color: _muted),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildEmptyHint(String message) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFFF8F5EF),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE8DECE)),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: _muted, height: 1.5),
          ),
        ),
      ),
    );
  }

  BoxDecoration _panelDecoration({Color background = _panel, double radius = 24}) {
    return BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: const Color(0xFFE7DDCE)),
      boxShadow: const [
        BoxShadow(color: Color(0x12000000), blurRadius: 28, offset: Offset(0, 12)),
      ],
    );
  }

  List<InlineSpan> _buildJsonSpans(dynamic value, String query, {int indent = 0}) {
    final spans = <InlineSpan>[];
    final currentIndent = '  ' * indent;
    final nextIndent = '  ' * (indent + 1);

    void append(String text, String styleKey) {
      spans.addAll(_highlightedSegments(text, query, _jsonStyles[styleKey]!));
    }

    if (value is Map<String, dynamic>) {
      append('{\n', 'punct');
      final entries = value.entries.toList(growable: false);
      for (var i = 0; i < entries.length; i++) {
        append(nextIndent, 'punct');
        append(jsonEncode(entries[i].key), 'key');
        append(': ', 'punct');
        spans.addAll(_buildJsonSpans(entries[i].value, query, indent: indent + 1));
        if (i < entries.length - 1) append(',', 'punct');
        append('\n', 'punct');
      }
      append('$currentIndent}', 'punct');
      return spans;
    }

    if (value is List<dynamic>) {
      append('[\n', 'punct');
      for (var i = 0; i < value.length; i++) {
        append(nextIndent, 'punct');
        spans.addAll(_buildJsonSpans(value[i], query, indent: indent + 1));
        if (i < value.length - 1) append(',', 'punct');
        append('\n', 'punct');
      }
      append('$currentIndent]', 'punct');
      return spans;
    }

    if (value is String) {
      append(jsonEncode(value), 'string');
      return spans;
    }

    if (value is num) {
      append(value.toString(), 'number');
      return spans;
    }

    if (value is bool) {
      append(value.toString(), 'boolean');
      return spans;
    }

    append('null', 'null');
    return spans;
  }

  List<InlineSpan> _highlightedSegments(String text, String query, TextStyle style) {
    if (query.isEmpty) return <InlineSpan>[TextSpan(text: text, style: style)];

    final lowerText = text.toLowerCase();
    final lowerQuery = query.toLowerCase();
    final spans = <InlineSpan>[];
    var start = 0;

    while (true) {
      final index = lowerText.indexOf(lowerQuery, start);
      if (index < 0) {
        if (start < text.length) {
          spans.add(TextSpan(text: text.substring(start), style: style));
        }
        break;
      }
      if (index > start) {
        spans.add(TextSpan(text: text.substring(start, index), style: style));
      }
      spans.add(
        TextSpan(
          text: text.substring(index, index + lowerQuery.length),
          style: style.copyWith(backgroundColor: _highlight, color: _ink, fontWeight: FontWeight.w700),
        ),
      );
      start = index + lowerQuery.length;
    }

    return spans;
  }
}


class _ExternalScrollbarViewport extends StatefulWidget {
  const _ExternalScrollbarViewport({
    required this.controller,
    required this.axis,
    required this.child,
  });

  final ScrollController controller;
  final Axis axis;
  final Widget child;

  @override
  State<_ExternalScrollbarViewport> createState() => _ExternalScrollbarViewportState();
}

class _ExternalScrollbarViewportState extends State<_ExternalScrollbarViewport> {
  static const double _trackThickness = 12;
  static const double _trackGap = 8;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handleScroll);
  }

  @override
  void didUpdateWidget(covariant _ExternalScrollbarViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleScroll);
      widget.controller.addListener(_handleScroll);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleScroll);
    super.dispose();
  }

  void _handleScroll() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.axis == Axis.vertical) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: widget.child),
          const SizedBox(width: _trackGap),
          SizedBox(
            width: _trackThickness,
            child: LayoutBuilder(
              builder: (context, constraints) => _buildTrack(constraints.biggest),
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: widget.child),
        const SizedBox(height: _trackGap),
        SizedBox(
          height: _trackThickness,
          child: LayoutBuilder(
            builder: (context, constraints) => _buildTrack(constraints.biggest),
          ),
        ),
      ],
    );
  }

  Widget _buildTrack(Size size) {
    return _ExternalScrollbarTrack(
      controller: widget.controller,
      axis: widget.axis,
      size: size,
    );
  }
}

class _ExternalScrollbarTrack extends StatefulWidget {
  const _ExternalScrollbarTrack({
    required this.controller,
    required this.axis,
    required this.size,
  });

  final ScrollController controller;
  final Axis axis;
  final Size size;

  @override
  State<_ExternalScrollbarTrack> createState() => _ExternalScrollbarTrackState();
}

class _ExternalScrollbarTrackState extends State<_ExternalScrollbarTrack> {
  static const double _minThumbExtent = 44;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handleScroll);
  }

  @override
  void didUpdateWidget(covariant _ExternalScrollbarTrack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleScroll);
      widget.controller.addListener(_handleScroll);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleScroll);
    super.dispose();
  }

  void _handleScroll() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasClients = widget.controller.hasClients;
    final position = hasClients ? widget.controller.position : null;
    final hasDimensions = hasClients && position?.hasContentDimensions == true;
    final scrollPosition = hasDimensions ? position : null;
    final viewport = scrollPosition?.viewportDimension ?? 0.0;
    final maxScroll = scrollPosition?.maxScrollExtent ?? 0.0;
    final totalExtent = viewport + maxScroll;
    final trackExtent = widget.axis == Axis.vertical ? widget.size.height : widget.size.width;
    final thumbExtent = totalExtent <= 0
        ? trackExtent
        : (trackExtent * (viewport / totalExtent)).clamp(_minThumbExtent, trackExtent);
    final travelExtent = (trackExtent - thumbExtent).clamp(0.0, trackExtent);
    final thumbOffset = maxScroll <= 0 ? 0.0 : travelExtent * (widget.controller.offset / maxScroll);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: hasDimensions
          ? (details) {
              final local = details.localPosition;
              final targetOffset = widget.axis == Axis.vertical ? local.dy - (thumbExtent / 2) : local.dx - (thumbExtent / 2);
              final target = travelExtent <= 0 ? 0.0 : (targetOffset.clamp(0.0, travelExtent) / travelExtent) * maxScroll;
              widget.controller.jumpTo(target);
            }
          : null,
      onPanUpdate: hasDimensions
          ? (details) {
              if (maxScroll <= 0 || travelExtent <= 0) return;
              final delta = widget.axis == Axis.vertical ? details.delta.dy : details.delta.dx;
              final scrollDelta = delta * (maxScroll / travelExtent);
              final target = (widget.controller.offset + scrollDelta).clamp(0.0, maxScroll);
              widget.controller.jumpTo(target);
            }
          : null,
      child: CustomPaint(
        painter: _ExternalScrollbarPainter(
          axis: widget.axis,
          thumbOffset: thumbOffset,
          thumbExtent: thumbExtent,
          active: maxScroll > 0,
        ),
      ),
    );
  }
}

class _ExternalScrollbarPainter extends CustomPainter {
  const _ExternalScrollbarPainter({
    required this.axis,
    required this.thumbOffset,
    required this.thumbExtent,
    required this.active,
  });

  final Axis axis;
  final double thumbOffset;
  final double thumbExtent;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final trackPaint = Paint()..color = const Color(0x14A08F78);
    final thumbPaint = Paint()..color = active ? const Color(0xFF98A7B2) : const Color(0x66C9C1B4);
    final trackRadius = Radius.circular(axis == Axis.vertical ? size.width / 2 : size.height / 2);
    final trackRect = Offset.zero & size;
    canvas.drawRRect(RRect.fromRectAndRadius(trackRect, trackRadius), trackPaint);

    final thumbRect = axis == Axis.vertical
        ? Rect.fromLTWH(0, thumbOffset, size.width, thumbExtent)
        : Rect.fromLTWH(thumbOffset, 0, thumbExtent, size.height);
    canvas.drawRRect(RRect.fromRectAndRadius(thumbRect, trackRadius), thumbPaint);
  }

  @override
  bool shouldRepaint(covariant _ExternalScrollbarPainter oldDelegate) {
    return axis != oldDelegate.axis ||
        thumbOffset != oldDelegate.thumbOffset ||
        thumbExtent != oldDelegate.thumbExtent ||
        active != oldDelegate.active;
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text(subtitle, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: _muted)),
      ],
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12),
      ),
    );
  }
}

class _TypeDot extends StatelessWidget {
  const _TypeDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}





