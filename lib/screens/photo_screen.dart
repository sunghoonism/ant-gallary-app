import 'dart:io';
import 'dart:async';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import '../models/photo_folder.dart';
import '../providers/photo_provider.dart';
import '../utils/app_strings.dart';
import 'photo_detail_screen.dart';

class PhotoScreen extends StatefulWidget {
  final PhotoFolder folder;

  const PhotoScreen({Key? key, required this.folder}) : super(key: key);

  @override
  State<PhotoScreen> createState() => _PhotoScreenState();
}

class _PhotoScreenState extends State<PhotoScreen> {
  late ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _scrollController.addListener(_onScroll);
    
    // 빌드 사이클 이후에 사진 로드
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadPhotos();
      
      // 권한 이벤트 구독
      _subscribeToPermissionEvents();
    });
  }

  Future<void> _loadPhotos() async {
    try {
      debugPrint('_loadPhotos 시작: ${widget.folder.name}');
      final provider = Provider.of<PhotoProvider>(context, listen: false);
      
      // 현재 폴더의 사진을 다시 로드
      await provider.loadPhotos(widget.folder, reset: true);
      
      debugPrint('loadPhotos 완료, 사진 개수: ${provider.photos.length}');
      
      // 충분한 새로고침 시간 확보 (최소 0.5초)
      await Future.delayed(const Duration(milliseconds: 500));
      
      debugPrint('사진 목록 새로고침 완료: ${widget.folder.name}');
    } catch (e) {
      debugPrint('Photo loading error: $e');
      rethrow;
    }
  }

  StreamSubscription? _permissionSubscription;
  
  void _subscribeToPermissionEvents() {
    final provider = Provider.of<PhotoProvider>(context, listen: false);
    _permissionSubscription = provider.permissionEvents.listen((event) {
      if (event is Map<dynamic, dynamic> && 
          event['event'] == 'delete_permission_result') {
        debugPrint('권한 응답 이벤트 수신: $event');
        
        // 권한 응답 후 0.5초 후에 페이지 새로고침
        Future.delayed(const Duration(milliseconds: 500), () {
          if (mounted) {
            _loadPhotos();
          }
        });
      }
    });
  }
  
  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _permissionSubscription?.cancel();
    super.dispose();
  }

  // 스크롤 이벤트 처리
  void _onScroll() {
    if (_scrollController.position.pixels >= _scrollController.position.maxScrollExtent - 200) {
      // 스크롤이 끝에 가까워지면 더 많은 사진 로드
      _loadMorePhotos();
    }
  }

  // 더 많은 사진 로드
  Future<void> _loadMorePhotos() async {
    final provider = Provider.of<PhotoProvider>(context, listen: false);
    if (provider.hasMorePhotos && !provider.isLoading) {
      await provider.loadMorePhotos(widget.folder);
    }
  }

  // 폴더 선택 다이얼로그 표시
  Future<String?> _showFolderSelectionDialog() async {
    final provider = Provider.of<PhotoProvider>(context, listen: false);
    String? selectedFolderPath;
    
    await showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(AppStrings.get('select_folder')),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: provider.folders.length,
              itemBuilder: (context, index) {
                final folder = provider.folders[index];
                return ListTile(
                  title: Text(folder.name),
                  onTap: () {
                    selectedFolderPath = folder.path;
                    Navigator.pop(context);
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(AppStrings.cancel),
            ),
          ],
        );
      },
    );
    
    return selectedFolderPath;
  }

  // 선택된 사진 삭제 확인 다이얼로그
  Future<void> _confirmDeletePhotos() async {
    final provider = Provider.of<PhotoProvider>(context, listen: false);
    
    // 먼저 포맷팅된 문자열을 가져옵니다
    final deleteConfirmMessage = await AppStrings.deleteConfirmAsync(provider.selectedCount);
    
    if (!mounted) return;
    
    // 삭제 확인 대화상자
    final bool? confirmDelete = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(AppStrings.get('delete')),
        content: Text(deleteConfirmMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(AppStrings.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(AppStrings.get('delete')),
          ),
        ],
      ),
    );
    
    if (!mounted || confirmDelete != true) return;
    
    // 앱 내에서 직접 삭제
    final bool deleted = await provider.deleteSelectedPhotos();
    
    // 항상 페이지 새로고침
    if (mounted) {
      await _loadPhotos();
    }
    
    // 실제 삭제 결과를 알려준다
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(deleted
              ? AppStrings.get('delete_success')
              : AppStrings.get('delete_error')),
        ),
      );
    }
  }

  // 선택된 사진 이동 처리
  Future<void> _moveSelectedPhotos() async {
    final provider = Provider.of<PhotoProvider>(context, listen: false);
    
    final String? targetFolderPath = await _showFolderSelectionDialog();
    if (targetFolderPath != null && mounted) {
      final bool result = await provider.moveSelectedPhotos(targetFolderPath);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(result ? AppStrings.get('move_success') : AppStrings.get('move_error')),
          ),
        );
      }
    }
  }

  // 선택된 사진 공유 처리
  Future<void> _shareSelectedPhotos() async {
    final provider = Provider.of<PhotoProvider>(context, listen: false);
    
    final bool result = await provider.shareSelectedPhotos();
    if (mounted && !result) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('공유 중 오류가 발생했습니다.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<PhotoProvider>(
      builder: (ctx, provider, child) {
        return PopScope(
          canPop: !provider.isSelectionMode,
          onPopInvokedWithResult: (didPop, result) {
            if (!didPop && provider.isSelectionMode) {
              provider.cancelSelectionMode();
            }
          },
          child: Scaffold(
            appBar: _buildAppBar(provider),
            body: _buildBody(provider),
          ),
        );
      },
    );
  }

  AppBar _buildAppBar(PhotoProvider provider) {
    if (provider.isSelectionMode) {
      return AppBar(
        backgroundColor: Colors.black87,
        foregroundColor: Colors.white,
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => provider.cancelSelectionMode(),
        ),
        title: FutureBuilder<String>(
          future: AppStrings.selectedItemsAsync(provider.selectedCount),
          builder: (context, snapshot) {
            return Text(snapshot.data ?? '${provider.selectedCount}개 선택됨');
          },
        ),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            color: Colors.grey[800],
            onSelected: (value) {
              if (value == 'delete') {
                _confirmDeletePhotos();
              } else if (value == 'move') {
                _moveSelectedPhotos();
              } else if (value == 'share') {
                _shareSelectedPhotos();
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'delete',
                child: Row(
                  children: [
                    const Icon(Icons.delete, color: Colors.redAccent),
                    const SizedBox(width: 8),
                    Text(AppStrings.get('delete'), style: TextStyle(color: Colors.white)),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'move',
                child: Row(
                  children: [
                    const Icon(Icons.drive_file_move, color: Colors.blueAccent),
                    const SizedBox(width: 8),
                    Text(AppStrings.get('move'), style: TextStyle(color: Colors.white)),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'share',
                child: Row(
                  children: [
                    const Icon(Icons.share, color: Colors.greenAccent),
                    const SizedBox(width: 8),
                    Text(AppStrings.get('share'), style: TextStyle(color: Colors.white)),
                  ],
                ),
              ),
            ],
          ),
        ],
      );
    } else {
      return AppBar(
        title: Text(widget.folder.name),
        centerTitle: true,
      );
    }
  }

  Widget _buildBody(PhotoProvider provider) {
    if (provider.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (provider.error.isNotEmpty) {
      return RefreshIndicator(
        onRefresh: _loadPhotos,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Center(
              child: Padding(
                padding: const EdgeInsets.only(top: 100),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      provider.error,
                      style: const TextStyle(color: Colors.red),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton(
                      onPressed: () => _loadPhotos(),
                      child: Text(AppStrings.tryAgain),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (provider.photos.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadPhotos,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Center(
              child: Padding(
                padding: const EdgeInsets.only(top: 100),
                child: Text(AppStrings.noPhotosFound),
              ),
            ),
          ],
        ),
      );
    }

    // 날짜별로 사진 그룹화
    final photosByDate = _groupPhotosByDate(provider, provider.photos);
    final dates = photosByDate.keys.toList()..sort((a, b) => b.compareTo(a));

    // 모든 상황에서 RefreshIndicator 적용
    return RefreshIndicator(
      onRefresh: _loadPhotos,
      child: ListView.builder(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: dates.length + (provider.hasMorePhotos ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= dates.length) {
            // 로딩 인디케이터
            return const Padding(
              padding: EdgeInsets.all(16.0),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          
          final date = dates[index];
          final photos = photosByDate[date]!;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(
                  left: 16, right: 16, top: 16, bottom: 8
                ),
                child: Text(
                  _formatDate(date),
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                  ),
                ),
              ),
              MasonryGridView.count(
                crossAxisCount: 3,
                mainAxisSpacing: 4,
                crossAxisSpacing: 4,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: photos.length,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                itemBuilder: (context, index) {
                  return _buildPhotoItem(photos[index], provider);
                },
              ),
            ],
          );
        },
      ),
    );
  }

  // 날짜별로 사진 그룹화
  //
  // 기준은 파일 수정일이 아니라 provider가 미리 캐시해 둔 생성일(촬영일)이다.
  // 수정일은 복사/이동만 해도 바뀌어서 실제 촬영한 날과 어긋난다.
  Map<DateTime, List<File>> _groupPhotosByDate(
      PhotoProvider provider, List<File> photos) {
    final Map<DateTime, List<File>> photosByDate = {};

    for (final photo in photos) {
      final created = provider.photoDate(photo);

      // 날짜만 추출 (시간 제외)
      final date = DateTime(created.year, created.month, created.day);

      photosByDate.putIfAbsent(date, () => []).add(photo);
    }

    return photosByDate;
  }

  String _formatDate(DateTime date) {
    final now = DateTime.now();
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    
    if (date.year == now.year && date.month == now.month && date.day == now.day) {
      return AppStrings.today;
    } else if (date.year == yesterday.year && date.month == yesterday.month && date.day == yesterday.day) {
      return AppStrings.yesterday;
    } else {
      return DateFormat('yyyy/MM/dd').format(date);
    }
  }

  Widget _buildPhotoItem(File file, PhotoProvider provider) {
    final String id = file.path;
    final bool isSelected = provider.selectedPhotos.contains(file);
    
    return GestureDetector(
      onTap: () {
        if (provider.isSelectionMode) {
          provider.togglePhotoSelection(file);
        } else {
          provider.selectPhoto(file);
          Navigator.push(
            context, 
            MaterialPageRoute(
              builder: (context) => PhotoDetailScreen(file: file),
            ),
          ).then((hasChanges) async {
            debugPrint('PhotoDetailScreen에서 돌아옴: hasChanges = $hasChanges');
            // 편집 변경사항과 상관없이 항상 새로고침
            debugPrint('사진 상세보기에서 돌아옴, 새로고침 실행');
            try {
              await _loadPhotos();
              debugPrint('새로고침 완료');
            } catch (e) {
              debugPrint('새로고침 실패: $e');
            }
          });
        }
      },
      onLongPress: () {
        if (!provider.isSelectionMode) {
          provider.startSelectionMode(file);
        } else {
          provider.togglePhotoSelection(file);
        }
      },
      child: Stack(
        children: [
          Hero(
            tag: id,
            child: Container(
              decoration: BoxDecoration(
                border: isSelected
                    ? Border.all(color: Colors.blue, width: 3)
                    : null,
              ),
              child: _buildOptimizedImage(file, provider),
            ),
          ),
          if (isSelected)
            Positioned(
              top: 5,
              right: 5,
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.blue,
                  borderRadius: BorderRadius.circular(15),
                ),
                padding: const EdgeInsets.all(2),
                child: const Icon(
                  Icons.check,
                  color: Colors.white,
                  size: 18,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // 최적화된 이미지 위젯
  Widget _buildOptimizedImage(File file, PhotoProvider provider) {
    final Uint8List? thumbnail = provider.getThumbnail(file.path);
    
    if (thumbnail != null) {
      // 캐시된 썸네일 사용
      return Image.memory(
        thumbnail,
        fit: BoxFit.cover,
        gaplessPlayback: true,
      );
    } else {
      // 썸네일이 없으면 로딩 표시 후 원본 이미지 로드
      return FutureBuilder<Uint8List?>(
        future: provider.getThumbnail(file.path) != null 
            ? Future.value(provider.getThumbnail(file.path))
            : _loadThumbnailAsync(file, provider),
        builder: (context, snapshot) {
          if (snapshot.hasData && snapshot.data != null) {
            return Image.memory(
              snapshot.data!,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            );
          } else if (snapshot.hasError) {
            return Container(
              color: Colors.grey[300],
              child: const Center(
                child: Icon(
                  Icons.broken_image,
                  color: Colors.white,
                ),
              ),
            );
          } else {
            // 로딩 중이거나 썸네일이 없는 경우 플레이스홀더
            return Container(
              height: 120,
              color: Colors.grey[200],
              child: const Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            );
          }
        },
      );
    }
  }

  // 비동기로 썸네일 로드
  Future<Uint8List?> _loadThumbnailAsync(File file, PhotoProvider provider) async {
    try {
      return await provider.generateThumbnail(file);
    } catch (e) {
      debugPrint('썸네일 로드 실패: $e');
      return null;
    }
  }
} 