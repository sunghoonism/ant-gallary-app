import 'dart:io';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as path;
import '../utils/app_strings.dart';

class PhotoDetailScreen extends StatefulWidget {
  final File file;

  const PhotoDetailScreen({super.key, required this.file});

  @override
  State<PhotoDetailScreen> createState() => _PhotoDetailScreenState();
}

class _PhotoDetailScreenState extends State<PhotoDetailScreen> {
  Uint8List? _imageData;
  bool _isLoading = true;
  bool _isEditing = false;
  bool _hasChanges = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _loadImage();
  }

  Future<void> _loadImage() async {
    setState(() {
      _isLoading = true;
      _error = '';
    });

    try {
      if (!mounted) return;

      // 이미지 파일과 바이트 데이터 모두 로드
      final bytes = await widget.file.readAsBytes();
      
      setState(() {
        _imageData = bytes;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      
      setState(() {
        _error = AppStrings.cannotLoadImage(e.toString());
        _isLoading = false;
      });
    }
  }

  Future<void> _rotateImage() async {
    if (_imageData == null) return;

    setState(() {
      _isEditing = true;
    });

    try {
      final image = img.decodeImage(_imageData!);
      if (image != null) {
        final rotatedImage = img.copyRotate(image, angle: 90);
        final rotatedBytes = Uint8List.fromList(img.encodeJpg(rotatedImage, quality: 90));
        
        setState(() {
          _imageData = rotatedBytes;
          _hasChanges = true;
          _isEditing = false;
        });
        debugPrint('회전 완료, _hasChanges = $_hasChanges');
      }
    } catch (e) {
      setState(() {
        _isEditing = false;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('회전 실패: $e')),
        );
      }
    }
  }

  Future<void> _flipHorizontal() async {
    if (_imageData == null) return;

    setState(() {
      _isEditing = true;
    });

    try {
      final image = img.decodeImage(_imageData!);
      if (image != null) {
        final flippedImage = img.flipHorizontal(image);
        final flippedBytes = Uint8List.fromList(img.encodeJpg(flippedImage, quality: 90));
        
        setState(() {
          _imageData = flippedBytes;
          _hasChanges = true;
          _isEditing = false;
        });
        debugPrint('좌우 반전 완료, _hasChanges = $_hasChanges');
      }
    } catch (e) {
      setState(() {
        _isEditing = false;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('좌우 반전 실패: $e')),
        );
      }
    }
  }

  Future<void> _flipVertical() async {
    if (_imageData == null) return;

    setState(() {
      _isEditing = true;
    });

    try {
      final image = img.decodeImage(_imageData!);
      if (image != null) {
        final flippedImage = img.flipVertical(image);
        final flippedBytes = Uint8List.fromList(img.encodeJpg(flippedImage, quality: 90));
        
        setState(() {
          _imageData = flippedBytes;
          _hasChanges = true;
          _isEditing = false;
        });
        debugPrint('상하 반전 완료, _hasChanges = $_hasChanges');
      }
    } catch (e) {
      setState(() {
        _isEditing = false;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('상하 반전 실패: $e')),
        );
      }
    }
  }

  Future<void> _saveChanges() async {
    if (_imageData == null || !_hasChanges) return;

    setState(() {
      _isEditing = true;
    });

    try {
      // 새 파일 이름 생성 (원본 파일명에 _edited 추가)
      final originalPath = widget.file.path;
      final directory = path.dirname(originalPath);
      final fileName = path.basenameWithoutExtension(originalPath);
      final extension = path.extension(originalPath);
      final newPath = path.join(directory, '${fileName}_edited$extension');

      // 파일 저장
      final newFile = File(newPath);
      await newFile.writeAsBytes(_imageData!);

      setState(() {
        _hasChanges = false;
        _isEditing = false;
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('이미지가 저장되었습니다')),
        );
      }
    } catch (e) {
      setState(() {
        _isEditing = false;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('저장 실패: $e')),
        );
      }
    }
  }

  Future<void> _resetChanges() async {
    if (!_hasChanges) return;

    // 원본 이미지로 되돌리기
    try {
      final bytes = await widget.file.readAsBytes();
      setState(() {
        _imageData = bytes;
        _hasChanges = false;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('원본 복원 실패: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          // 시스템 뒤로가기 버튼 처리
          debugPrint('시스템 뒤로가기 버튼, _hasChanges = $_hasChanges');
          Navigator.pop(context, _hasChanges);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () {
              // 뒤로가기 시 변경사항 전달
              debugPrint('AppBar 뒤로가기 버튼, _hasChanges = $_hasChanges');
              Navigator.pop(context, _hasChanges);
            },
          ),
          actions: [
            if (_hasChanges) ...[
              IconButton(
                icon: const Icon(Icons.undo),
                onPressed: _resetChanges,
                tooltip: '원본으로 되돌리기',
              ),
              IconButton(
                icon: const Icon(Icons.save),
                onPressed: _isEditing ? null : _saveChanges,
                tooltip: '저장',
              ),
            ],
          ],
        ),
        body: _buildContent(),
        bottomNavigationBar: _buildBottomInfo(),
      ),
    );
  }

  Widget _buildContent() {
    if (_isLoading) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }

    if (_error.isNotEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              _error,
              style: const TextStyle(color: Colors.white),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _loadImage,
              child: Text(AppStrings.tryAgain),
            ),
          ],
        ),
      );
    }

    if (_imageData == null) {
      return Center(
        child: Text(
          AppStrings.imageNotFound,
          style: const TextStyle(color: Colors.white),
        ),
      );
    }

    return Stack(
      children: [
        Center(
          child: InteractiveViewer(
            minScale: 0.5,
            maxScale: 3.0,
            child: Hero(
              tag: widget.file.path,
              child: Image.memory(
                _imageData!,
                fit: BoxFit.contain,
                width: double.infinity,
                height: double.infinity,
                gaplessPlayback: true,
                errorBuilder: (context, error, stackTrace) {
                  return Container(
                    color: Colors.grey[800],
                    child: const Center(
                      child: Icon(
                        Icons.broken_image,
                        color: Colors.white,
                        size: 64,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        // 편집 중 로딩 오버레이
        if (_isEditing)
          Container(
            color: Colors.black54,
            child: const Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(color: Colors.white),
                  SizedBox(height: 16),
                  Text(
                    '처리 중...',
                    style: TextStyle(color: Colors.white, fontSize: 16),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildBottomInfo() {
    // 파일 경로에서 파일 이름만 추출
    String fileName = widget.file.path.split('/').last;
    
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.all(16.0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 편집 컨트롤
          if (_imageData != null) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _buildControlButton(
                  icon: Icons.rotate_right,
                  label: '회전',
                  onPressed: _isEditing ? null : _rotateImage,
                ),
                _buildControlButton(
                  icon: Icons.flip,
                  label: '좌우 반전',
                  onPressed: _isEditing ? null : _flipHorizontal,
                ),
                _buildControlButton(
                  icon: Icons.flip,
                  label: '상하 반전',
                  onPressed: _isEditing ? null : _flipVertical,
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Divider(color: Colors.grey),
            const SizedBox(height: 8),
          ],
          // 파일 정보
          Text(
            fileName,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                DateFormat('yyyy/MM/dd HH:mm').format(widget.file.lastModifiedSync()),
                style: const TextStyle(color: Colors.white70),
              ),
              if (_hasChanges)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.orange,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    '편집됨',
                    style: TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildControlButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          onPressed: onPressed,
          icon: Icon(icon, color: Colors.white, size: 28),
          style: IconButton.styleFrom(
            backgroundColor: onPressed != null ? Colors.grey[800] : Colors.grey[600],
            padding: const EdgeInsets.all(12),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: TextStyle(
            color: onPressed != null ? Colors.white : Colors.grey, 
            fontSize: 11
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    super.dispose();
  }
} 