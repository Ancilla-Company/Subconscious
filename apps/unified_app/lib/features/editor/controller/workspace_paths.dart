/// Workspace-relative path helpers shared by the dashboard and the editor.
library;

/// Returns [path] with forward slashes, the form the engine always uses.
String normalizeWorkspacePath(String path) => path.replaceAll('\\', '/');

/// The stable key of a file within one of a workspace's directory roots.
String workspaceFileKey(int rootIndex, String path) =>
    '$rootIndex:${normalizeWorkspacePath(path)}';

/// A stable reference to a file within one of a workspace's directory roots.
final class WorkspaceFileReference {
  WorkspaceFileReference({required this.rootIndex, required this.path})
    : key = workspaceFileKey(rootIndex, path);

  final int rootIndex;
  final String path;
  final String key;

  factory WorkspaceFileReference.fromJson(Map<String, dynamic> json) {
    final Object? rootIndex = json['rootIndex'];
    final Object? path = json['path'];
    if (rootIndex is! int || rootIndex < 0 || path is! String || path.isEmpty) {
      throw const FormatException('Invalid workspace file reference.');
    }
    return WorkspaceFileReference(rootIndex: rootIndex, path: path);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'rootIndex': rootIndex,
    'path': path,
    'key': key,
  };
}

/// A file or directory that was moved, possibly between workspace roots.
final class WorkspaceFileMove {
  const WorkspaceFileMove({
    required this.sourceRootIndex,
    required this.sourcePath,
    required this.destinationRootIndex,
    required this.destinationPath,
    required this.isDirectory,
  });

  final int sourceRootIndex;
  final String sourcePath;
  final int destinationRootIndex;
  final String destinationPath;
  final bool isDirectory;
}

/// Returns where [path] ends up after [move], or null when it is unaffected.
String? rebaseWorkspacePath({
  required int rootIndex,
  required String path,
  required WorkspaceFileMove move,
}) {
  if (rootIndex != move.sourceRootIndex) return null;
  final String normalized = normalizeWorkspacePath(path);
  final String source = normalizeWorkspacePath(move.sourcePath);
  if (normalized == source) return move.destinationPath;
  if (move.isDirectory && normalized.startsWith('$source/')) {
    return '${move.destinationPath}${normalized.substring(source.length)}';
  }
  return null;
}

/// Whether [path] in [rootIndex] is [targetPath] itself or, when the target is
/// a directory, anything inside it. Used to find what a delete takes with it.
bool isWorkspacePathAtOrUnder({
  required int rootIndex,
  required String path,
  required int targetRootIndex,
  required String targetPath,
  required bool targetIsDirectory,
}) {
  if (rootIndex != targetRootIndex) return false;
  final String normalized = normalizeWorkspacePath(path);
  final String target = normalizeWorkspacePath(targetPath);
  if (normalized == target) return true;
  return targetIsDirectory && normalized.startsWith('$target/');
}

/// Where an engine path lies among a workspace's directory [roots] (absolute
/// folder paths, in root-index order): its root and its path relative to it,
/// or null when it is in none of them. A relative [path] is taken as relative
/// to the first root, as the engine's file tools do. Windows paths compare
/// without regard to case or slash direction.
WorkspaceFileReference? workspaceReferenceForPath(
  String path,
  List<String> roots,
) {
  String clean(String value) {
    String result = normalizeWorkspacePath(value.trim());
    while (result.length > 1 && result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  final String target = clean(path);
  if (target.isEmpty) return null;
  final bool absolute =
      target.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(target);
  if (!absolute) {
    if (roots.isEmpty || target.split('/').contains('..')) return null;
    final String relative = target.startsWith('./')
        ? target.substring(2)
        : target;
    return WorkspaceFileReference(rootIndex: 0, path: relative);
  }
  for (int index = 0; index < roots.length; index++) {
    final String root = clean(roots[index]);
    if (root.isEmpty) continue;
    final bool windows = RegExp(r'^[A-Za-z]:').hasMatch(root);
    final String a = windows ? target.toLowerCase() : target;
    final String b = windows ? root.toLowerCase() : root;
    if (a.length > b.length && a.startsWith('$b/')) {
      return WorkspaceFileReference(
        rootIndex: index,
        path: target.substring(root.length + 1),
      );
    }
  }
  return null;
}
