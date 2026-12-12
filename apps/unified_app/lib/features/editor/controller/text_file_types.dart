import 'file_gateway.dart';

/// Extensions of files that are not text: CAD models, images, audio and
/// video, archives, office documents, executables, databases and fonts.
/// Everything else (code, markdown, plain text, config, files without an
/// extension) counts as text.
const Set<String> binaryFileExtensions = <String>{
  // CAD and 3D
  'dwg', 'dxf', 'dwf', 'step', 'stp', 'iges', 'igs', 'stl', 'obj', 'fbx',
  '3ds', '3mf', 'blend', 'sldprt', 'sldasm', 'slddrw', 'ipt', 'iam', 'catpart',
  'catproduct', 'prt', 'asm', 'f3d', 'skp', 'glb', 'gltf', 'ifc', 'rvt', 'x_t',
  'x_b', 'sat', 'jt', 'ply',
  // Images
  'png', 'jpg', 'jpeg', 'gif', 'bmp', 'webp', 'svg', 'ico', 'tif', 'tiff',
  'heic', 'heif', 'avif', 'psd', 'ai', 'eps', 'raw', 'cr2', 'nef', 'dng',
  'xcf', 'sketch', 'fig',
  // Audio and video
  'mp3', 'wav', 'flac', 'ogg', 'oga', 'opus', 'm4a', 'aac', 'wma', 'mid',
  'midi', 'mp4', 'm4v', 'mov', 'avi', 'mkv', 'webm', 'wmv', 'flv', 'mpg',
  'mpeg',
  // Documents
  'pdf', 'doc', 'docx', 'xls', 'xlsx', 'xlsm', 'ppt', 'pptx', 'odt', 'ods',
  'odp', 'rtf', 'epub', 'mobi', 'pages', 'numbers', 'key', 'one', 'vsdx',
  // Archives
  'zip', 'rar', '7z', 'tar', 'gz', 'tgz', 'bz2', 'xz', 'zst', 'lz', 'lzma',
  'cab', 'iso', 'dmg', 'jar', 'war', 'apk', 'aab', 'ipa', 'msi', 'msix',
  'deb', 'rpm', 'nupkg', 'whl', 'crx', 'vsix',
  // Executables and compiled code
  'exe', 'dll', 'so', 'dylib', 'bin', 'o', 'a', 'lib', 'pdb', 'class',
  'pyc', 'pyo', 'wasm', 'dex', 'elf', 'sys', 'com',
  // Data and databases
  'db', 'sqlite', 'sqlite3', 'mdb', 'accdb', 'parquet', 'avro', 'orc',
  'feather', 'npy', 'npz', 'pkl', 'pickle', 'h5', 'hdf5', 'onnx', 'pt',
  'pth', 'safetensors', 'gguf', 'ckpt', 'tflite', 'mat', 'dat', 'pak',
  // Fonts
  'ttf', 'otf', 'woff', 'woff2', 'eot',
};

/// Whether [path] names a text file: something the editor opens as text and
/// a diff can be shown for. Images and documents the editor previews
/// ([PreviewKind]) and every [binaryFileExtensions] entry are not.
bool isTextFilePath(String path) {
  if (PreviewKind.forPath(path) != null) return false;
  final String name = path.replaceAll(r'\', '/').split('/').last.toLowerCase();
  final int dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return true;
  return !binaryFileExtensions.contains(name.substring(dot + 1));
}
