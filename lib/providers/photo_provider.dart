import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:path/path.dart' as path;
import 'package:flutter/services.dart';
import 'dart:typed_data';
import 'dart:ui' as ui;
import '../models/photo_folder.dart';

class PhotoProvider extends ChangeNotifier {
  List<PhotoFolder> _folders = [];
  List<File> _photos = [];
  File? _selectedPhoto;
  bool _isLoading = false;
  String _error = '';
  
  // 기본 AntCamera 폴더 경로
  String? _defaultAntCameraPath;
  
  // 초기화 플래그
  bool _initialized = false;

  // 선택 모드 관련 변수
  bool _isSelectionMode = false;
  final Set<File> _selectedPhotos = {};

  // 썸네일 캐시
  final Map<String, Uint8List> _thumbnailCache = {};
  Directory? _cacheDir;

  // 배치 로딩 관련
  static const int _batchSize = 20;
  int _currentBatch = 0;
  bool _hasMorePhotos = true;

  List<PhotoFolder> get folders => _folders;
  List<File> get photos => _photos;
  File? get selectedPhoto => _selectedPhoto;
  bool get isLoading => _isLoading;
  String get error => _error;
  String? get defaultAntCameraPath => _defaultAntCameraPath;
  
  // 선택 모드 getter
  bool get isSelectionMode => _isSelectionMode;
  Set<File> get selectedPhotos => _selectedPhotos;
  int get selectedCount => _selectedPhotos.length;

  // 배치 로딩 getter
  bool get hasMorePhotos => _hasMorePhotos;

  // 썸네일 캐시 getter
  Uint8List? getThumbnail(String filePath) => _thumbnailCache[filePath];

  // 권한 이벤트 스트림
  static const EventChannel _permissionEventChannel =
      EventChannel('com.ant_revolution.ant_gallary/permission_events');
  Stream<dynamic>? _permissionEvents;
  Stream<dynamic> get permissionEvents {
    _permissionEvents ??= _permissionEventChannel
        .receiveBroadcastStream()
        .asBroadcastStream();
    return _permissionEvents!;
  }

  PhotoProvider() {
    // 생성자에서는 초기화만 예약
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initAsync();
    });
  }

  // 비동기 초기화 작업
  Future<void> _initAsync() async {
    if (_initialized) return;
    try {
      // 캐시 디렉토리 초기화
      await _initCacheDirectory();
      
      // 권한 요청
      bool permissionGranted = false;
      
      // 권한 요청 - 이미지 읽기 권한 요청
      final storageStatus = await Permission.storage.request();
      final photosStatus = await Permission.photos.request();
      
      // Android 13+ (API 33+)에서는 미디어 이미지 권한 필요
      if (Platform.isAndroid) {
        try {
          if (await Permission.mediaLibrary.request().isGranted) {
            debugPrint('미디어 라이브러리 권한 획득');
          }
          
          // READ_MEDIA_IMAGES 권한 요청
          final mediaImagesStatus = await Permission.manageExternalStorage.request();
          if (mediaImagesStatus.isGranted) {
            debugPrint('미디어 이미지 관리 권한 획득');
            permissionGranted = true;
          }
        } catch (e) {
          debugPrint('권한 요청 오류: $e');
        }
      }
      
      permissionGranted = permissionGranted || storageStatus.isGranted || photosStatus.isGranted;
      
      // 권한 없음
      if (!permissionGranted) {
        _error = 'Gallery access permission denied.';
        notifyListeners();
        return;
      }

      // AntCamera 폴더 경로 찾기
      await _findDefaultAntCameraPath();
      
      // 초기화 완료
      _initialized = true;
      
      // 폴더 로드 (별도 호출)
      await loadFolders();
    } catch (e) {
      _error = 'Initialization error: $e';
      debugPrint(_error);
      notifyListeners();
    }
  }

  // 캐시 디렉토리 초기화
  Future<void> _initCacheDirectory() async {
    try {
      final Directory tempDir = await getTemporaryDirectory();
      _cacheDir = Directory(path.join(tempDir.path, 'thumbnails'));
      if (!await _cacheDir!.exists()) {
        await _cacheDir!.create(recursive: true);
      }
    } catch (e) {
      debugPrint('캐시 디렉토리 초기화 실패: $e');
    }
  }

  // 썸네일 생성
  Future<Uint8List?> _generateThumbnail(File imageFile) async {
    try {
      // 캐시에서 확인
      final String cacheKey = imageFile.path;
      if (_thumbnailCache.containsKey(cacheKey)) {
        return _thumbnailCache[cacheKey];
      }

      // 파일 캐시에서 확인
      final String fileName = path.basenameWithoutExtension(imageFile.path);
      final File cacheFile = File(path.join(_cacheDir!.path, '$fileName.thumb'));
      
      if (await cacheFile.exists()) {
        final Uint8List cachedBytes = await cacheFile.readAsBytes();
        _thumbnailCache[cacheKey] = cachedBytes;
        return cachedBytes;
      }

      // 썸네일 생성
      final Uint8List imageBytes = await imageFile.readAsBytes();
      final ui.Codec codec = await ui.instantiateImageCodec(
        imageBytes,
        targetWidth: 300,
        targetHeight: 300,
      );
      final ui.FrameInfo frameInfo = await codec.getNextFrame();
      final ui.Image image = frameInfo.image;
      
      final ByteData? byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData != null) {
        final Uint8List thumbnailBytes = byteData.buffer.asUint8List();
        
        // 메모리 캐시에 저장
        _thumbnailCache[cacheKey] = thumbnailBytes;
        
        // 파일 캐시에 저장
        try {
          await cacheFile.writeAsBytes(thumbnailBytes);
        } catch (e) {
          debugPrint('썸네일 파일 캐시 저장 실패: $e');
        }
        
        return thumbnailBytes;
      }
    } catch (e) {
      debugPrint('썸네일 생성 실패: ${imageFile.path} - $e');
    }
    return null;
  }

  Future<void> _findDefaultAntCameraPath() async {
    try {
      // 안드로이드에서 표준 DCIM 경로 사용
      String dcimPath = '/storage/emulated/0/DCIM';
      String antCameraPath = '$dcimPath/AntCamera';
      
      try {
        final externalDir = await getExternalStorageDirectory();
        if (externalDir != null) {
          // 상대 경로 대신 절대 경로로 바로 설정
          dcimPath = '/storage/emulated/0/DCIM';
          antCameraPath = '$dcimPath/AntCamera';
          
          // 경로 유효성 확인
          Directory antCameraDir = Directory(antCameraPath);
          if (await antCameraDir.exists()) {
            _defaultAntCameraPath = antCameraPath;
          } else {
            // 폴더가 없으면 생성
            await antCameraDir.create(recursive: true);
            _defaultAntCameraPath = antCameraPath;
          }
        } else {
          // 외부 저장소 접근 실패 시 기본 경로 사용
          _defaultAntCameraPath = antCameraPath;
        }
      } catch (e) {
        // 오류 발생 시 기본 경로 사용
        debugPrint('DCIM path access error, using default path: $e');
        _defaultAntCameraPath = antCameraPath;
      }
    } catch (e) {
      _error = 'Error finding AntCamera folder: $e';
      debugPrint(_error);
    }
  }

  Future<void> loadFolders() async {
    if (!_initialized) {
      // 초기화되지 않았다면 작업 취소
      return;
    }
    
    // 디렉토리 캐시 비우기 (새로고침을 위함)
    clearCache();
    
    // 로딩 시작
    _setLoading(true);
    
    try {
      if (_defaultAntCameraPath == null) {
        _error = 'Cannot find AntCamera folder.';
        _setLoading(false);
        return;
      }
      
      List<PhotoFolder> newFolders = [];
      final Directory antCameraDir = Directory(_defaultAntCameraPath!);
      
      if (await antCameraDir.exists()) {
        // AntCamera 폴더 내의 하위 폴더들 찾기
        List<FileSystemEntity> entities = [];
        try {
          entities = await antCameraDir.list().toList();
        } catch (e) {
          debugPrint('Error reading folder list: $e');
          _error = 'Cannot read folder list: $e';
          _setLoading(false);
          return;
        }
        
        // 하위 폴더 처리
        for (var entity in entities) {
          if (entity is Directory) {
            try {
              // 각 폴더 내 이미지 파일 수 확인 (새로고침 시 갱신)
              PhotoFolder processedFolder = await _processDirectory(entity);
              if (processedFolder.path.isNotEmpty) {
                newFolders.add(processedFolder);
              }
            } catch (e) {
              debugPrint('Folder processing error (ignored): $e');
              // 개별 폴더 오류는 무시하고 계속 진행
            }
          }
        }
        
        // Root folder is not displayed
      } else {
        // AntCamera 폴더가 없으면 생성
        try {
          await antCameraDir.create(recursive: true);
        } catch (e) {
          debugPrint('Error creating AntCamera folder: $e');
        }
      }
      
      // 날짜순으로 정렬 (최신순)
      newFolders.sort((a, b) {
        if (a.lastModified != null && b.lastModified != null) {
          return b.lastModified!.compareTo(a.lastModified!);
        } else if (a.lastModified != null) {
          return -1;
        } else if (b.lastModified != null) {
          return 1;
        }
        return 0;
      });
      
      // 폴더 목록 업데이트
      _folders = newFolders;
      
    } catch (e) {
      _error = 'Error loading folders: $e';
      debugPrint(_error);
    } finally {
      // 로딩 종료
      _setLoading(false);
    }
  }
  
  // 디렉토리 처리 헬퍼 메소드
  Future<PhotoFolder> _processDirectory(Directory dir, {String? name, String? id}) async {
    final dirName = name ?? path.basename(dir.path);
    final dirId = id ?? dir.path;
    
    // 이미지 파일만 필터링
    List<FileSystemEntity> files = [];
    try {
      files = await dir
          .list()
          .where((entity) => 
              entity is File && 
              ['.jpg', '.jpeg', '.png'].contains(path.extension(entity.path).toLowerCase()))
          .toList();
    } catch (e) {
      debugPrint('Error reading directory contents: $e');
      // 오류 발생 시 빈 목록 사용
    }
    
    if (files.isNotEmpty) {
      // 날짜순으로 정렬
      files.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
      
      // 최신 파일을 썸네일로 사용
      final File thumbnailFile = files.first as File;
      
      return PhotoFolder(
        id: dirId,
        name: dirName,
        path: dir.path,
        thumbnailFile: thumbnailFile,
        lastModified: thumbnailFile.statSync().modified,
        photos: files.map((e) => e as File).toList(),
      );
    } else {
      return PhotoFolder(
        id: dirId,
        name: dirName,
        path: dir.path,
      );
    }
  }

  // 배치 로딩으로 사진 로드
  Future<void> loadPhotos(PhotoFolder folder, {bool reset = true}) async {
    if (reset) {
      _currentBatch = 0;
      _hasMorePhotos = true;
      _photos.clear();
    }

    // 빌드 중 호출되는 것을 방지하기 위해 한 틱 지연
    await Future.microtask(() {});
    
    // 로딩 시작
    _setLoading(true);
    
    try {
      // 디렉토리에서 이미지 파일들 로드
      final Directory dir = Directory(folder.path);
      if (await dir.exists()) {
        final List<FileSystemEntity> allFiles = await dir
            .list()
            .where((entity) => 
                entity is File && 
                ['.jpg', '.jpeg', '.png'].contains(path.extension(entity.path).toLowerCase()))
            .toList();
        
        // 날짜 기준으로 정렬 (최신순)
        allFiles.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
        
        // 배치 로딩
        final int startIndex = _currentBatch * _batchSize;
        final int endIndex = (startIndex + _batchSize).clamp(0, allFiles.length);
        
        if (startIndex < allFiles.length) {
          final List<File> batchFiles = allFiles
              .sublist(startIndex, endIndex)
              .map((e) => e as File)
              .toList();
          
          if (reset) {
            _photos = batchFiles;
          } else {
            _photos.addAll(batchFiles);
          }
          
          // 백그라운드에서 썸네일 생성
          _generateThumbnailsInBackground(batchFiles);
          
          _currentBatch++;
          _hasMorePhotos = endIndex < allFiles.length;
        } else {
          _hasMorePhotos = false;
        }
      }
    } catch (e) {
      _error = 'Error loading photos: $e';
      debugPrint(_error);
    } finally {
      // 로딩 종료
      _setLoading(false);
    }
  }

  // 백그라운드에서 썸네일 생성
  void _generateThumbnailsInBackground(List<File> files) {
    for (final file in files) {
      // 각 썸네일을 비동기로 생성
      _generateThumbnail(file).then((thumbnail) {
        if (thumbnail != null) {
          // UI 업데이트는 필요시에만
          notifyListeners();
        }
      }).catchError((e) {
        debugPrint('백그라운드 썸네일 생성 실패: ${file.path} - $e');
      });
    }
  }

  // 더 많은 사진 로드
  Future<void> loadMorePhotos(PhotoFolder folder) async {
    if (!_hasMorePhotos || _isLoading) return;
    await loadPhotos(folder, reset: false);
  }

  void selectPhoto(File file) {
    _selectedPhoto = file;
    notifyListeners();
  }
  
  void clearSelectedPhoto() {
    _selectedPhoto = null;
    notifyListeners();
  }
  
  // 로딩 상태 안전하게 변경
  void _setLoading(bool loading) {
    _isLoading = loading;
    notifyListeners();
  }

  // 루트 폴더 경로 설정 메서드 추가
  Future<void> setRootFolderPath(String newPath) async {
    try {
      // 입력 경로 유효성 검사
      if (newPath.isEmpty) {
        throw Exception('Invalid path.');
      }
      
      debugPrint('Setting path: $newPath');
      
      // 디렉토리 객체 생성
      Directory dir = Directory(newPath);
      
      // 실제 절대 경로 확인
      String absolutePath = dir.absolute.path;
      debugPrint('Absolute path: $absolutePath');
      
      // 디렉토리 존재 확인
      bool exists = false;
      try {
        exists = await dir.exists();
      } catch (e) {
        debugPrint('Error checking directory existence: $e');
        // 오류 발생 시 기본 경로로 대체
        newPath = '/storage/emulated/0/DCIM/AntCamera';
        dir = Directory(newPath);
        absolutePath = dir.absolute.path;
        exists = await dir.exists();
      }
      
      if (!exists) {
        // 폴더가 없으면 생성 시도
        try {
          await dir.create(recursive: true);
          debugPrint('New folder created: $absolutePath');
        } catch (e) {
          debugPrint('Error trying to create folder: $e');
          throw Exception('Cannot create folder. Please check storage permissions.');
        }
      } else {
        // 폴더 접근 가능 여부 확인
        try {
          final fileList = await dir.list();
          await fileList.isEmpty; // 값을 사용하지는 않지만 비동기 완료 대기
          debugPrint('Folder is accessible: $absolutePath');
        } catch (e) {
          debugPrint('Folder access error: $e');
          throw Exception('Cannot access the selected folder. Please check permissions.');
        }
      }
      
      // 경로 설정 (절대 경로 사용)
      _defaultAntCameraPath = absolutePath;
      
      // 폴더 목록 다시 로드
      await loadFolders();
      
      debugPrint('Root folder set: $absolutePath');
    } catch (e) {
      _error = 'Error setting root folder: $e';
      debugPrint(_error);
      notifyListeners();
      throw e; // 에러를 다시 throw하여 UI에서 처리할 수 있게 함
    }
  }

  // 파일 시스템 캐시 비우기
  void clearCache() {
    try {
      // Android 10 이상에서는 MediaStore를 통해 접근할 수 있는 
      // 미디어 파일만 접근 가능하므로 특정 파일 시스템 캐시를
      // 직접 비우는 것은 필요하지 않음
      
      // 대신 이미지를 다시 로드할 때 최신 상태를 가져올 수 있도록
      // 캐시된 정보 무효화
      WidgetsBinding.instance.addPostFrameCallback((_) {
        notifyListeners();
      });
    } catch (e) {
      debugPrint('Error refreshing cache: $e');
      // 오류가 발생해도 앱 실행에 영향을 주지 않도록 무시
    }
  }

  // 선택 모드 시작
  void startSelectionMode(File initialPhoto) {
    _isSelectionMode = true;
    _selectedPhotos.clear();
    _selectedPhotos.add(initialPhoto);
    notifyListeners();
  }

  // 선택 모드 종료
  void cancelSelectionMode() {
    _isSelectionMode = false;
    _selectedPhotos.clear();
    notifyListeners();
  }

  // 사진 선택 토글
  void togglePhotoSelection(File photo) {
    if (_selectedPhotos.contains(photo)) {
      _selectedPhotos.remove(photo);
      // 모든 항목 선택 해제되면 선택 모드 종료
      if (_selectedPhotos.isEmpty) {
        _isSelectionMode = false;
      }
    } else {
      _selectedPhotos.add(photo);
    }
    notifyListeners();
  }

  // 선택된 사진 삭제
  Future<bool> deleteSelectedPhotos() async {
    if (_selectedPhotos.isEmpty) return false;
    
    final MethodChannel platform = MethodChannel('com.ant_revolution.ant_gallary/file_operations');
    
    for (final photo in _selectedPhotos.toList()) {
      try {
        final file = File(photo.path);
        if (await file.exists()) {
          // 먼저 플랫폼 채널을 통한 삭제 시도 (Android 10+ 최적화)
          try {
            await platform.invokeMethod('deleteFile', {'filePath': photo.path});
          } catch (e) {
            debugPrint('플랫폼 채널 삭제 실패: $e');
            // 플랫폼 채널 실패 시 일반 삭제 시도
            try {
              await file.delete();
            } catch (e2) {
              debugPrint('일반 파일 삭제 실패: $e2');
            }
          }
          
          // 선택 목록과 사진 목록에서 제거
          _selectedPhotos.remove(photo);
          _photos.removeWhere((p) => p.path == photo.path);

          // 폴더 내 사진 업데이트
          for (int i = 0; i < _folders.length; i++) {
            final folder = _folders[i];
            if (folder.photos.any((p) => p.path == photo.path)) {
              // 폴더에서 사진 제거
              final updatedPhotos = folder.photos.where((p) => p.path != photo.path).toList();
              
              // 썸네일 업데이트
              File? newThumbnail;
              if (updatedPhotos.isNotEmpty) {
                newThumbnail = updatedPhotos.first;
              }
              
              // 폴더 업데이트
              _folders[i] = folder.copyWith(
                photos: updatedPhotos,
                thumbnailFile: folder.thumbnailFile?.path == photo.path ? newThumbnail : folder.thumbnailFile,
              );
            }
          }
        } else {
          // 파일이 이미 존재하지 않으면 삭제된 것으로 간주
          _selectedPhotos.remove(photo);
          _photos.removeWhere((p) => p.path == photo.path);
        }
      } catch (e) {
        debugPrint('Error deleting photo: $e');
      }
    }
    
    // 선택 모드 종료
    _isSelectionMode = false;
    _selectedPhotos.clear();
    
    notifyListeners();
    return true;
  }

  // 선택된 사진 다른 폴더로 이동
  Future<bool> moveSelectedPhotos(String targetFolderPath) async {
    if (_selectedPhotos.isEmpty) return false;
    if (targetFolderPath.isEmpty) return false;
    
    bool success = true;
    final MethodChannel platform = MethodChannel('com.ant_revolution.ant_gallary/file_operations');
    
    try {
      // 대상 폴더 확인
      final Directory targetDir = Directory(targetFolderPath);
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }
      
      for (final photo in _selectedPhotos.toList()) {
        try {
          final File file = File(photo.path);
          if (await file.exists()) {
            // 새 파일 경로 생성
            final String fileName = path.basename(photo.path);
            final String newPath = path.join(targetFolderPath, fileName);
            
            // 같은 이름의 파일이 있으면 이름 변경
            String uniquePath = newPath;
            int count = 1;
            while (await File(uniquePath).exists()) {
              final String nameWithoutExtension = path.basenameWithoutExtension(fileName);
              final String extension = path.extension(fileName);
              uniquePath = path.join(targetFolderPath, '${nameWithoutExtension}_$count$extension');
              count++;
            }
            
            // 파일 복사
            final File newFile = await file.copy(uniquePath);
            
            // 원본 파일 삭제 - 플랫폼 채널을 통한 강력한 삭제 시도
            try {
              await platform.invokeMethod('deleteFile', {'filePath': photo.path});
              debugPrint('플랫폼 채널을 통한 원본 파일 삭제 성공: ${photo.path}');
            } catch (e) {
              debugPrint('플랫폼 채널 삭제 실패, 일반 삭제 시도: $e');
              // 플랫폼 채널 실패 시 일반 삭제 시도
              try {
                await file.delete();
                debugPrint('일반 파일 삭제 성공: ${photo.path}');
              } catch (e2) {
                debugPrint('일반 파일 삭제도 실패: $e2');
                success = false;
              }
            }
            
            // 선택 목록과 사진 목록에서 제거
            _selectedPhotos.remove(photo);
            _photos.removeWhere((p) => p.path == photo.path);
            
            // 폴더 내 사진 업데이트
            for (int i = 0; i < _folders.length; i++) {
              final folder = _folders[i];
              if (folder.photos.any((p) => p.path == photo.path)) {
                // 폴더에서 사진 제거
                final updatedPhotos = folder.photos.where((p) => p.path != photo.path).toList();
                
                // 썸네일 업데이트
                File? newThumbnail;
                if (updatedPhotos.isNotEmpty) {
                  newThumbnail = updatedPhotos.first;
                }
                
                // 폴더 업데이트
                _folders[i] = folder.copyWith(
                  photos: updatedPhotos,
                  thumbnailFile: folder.thumbnailFile?.path == photo.path ? newThumbnail : folder.thumbnailFile,
                );
              }
            }
          }
        } catch (e) {
          debugPrint('Error moving photo: $e');
          success = false;
        }
      }
      
      // 선택 모드 종료
      _isSelectionMode = false;
      _selectedPhotos.clear();
      
      notifyListeners();
      
      // 폴더 목록 새로고침
      await loadFolders();
      
      return success;
    } catch (e) {
      debugPrint('Error moving photos: $e');
      return false;
    }
  }

  // 선택된 사진 공유
  Future<bool> shareSelectedPhotos() async {
    if (_selectedPhotos.isEmpty) return false;
    
    final MethodChannel platform = MethodChannel('com.ant_revolution.ant_gallary/file_operations');
    
    try {
      // 선택된 사진들의 경로 목록 생성
      final List<String> filePaths = _selectedPhotos.map((photo) => photo.path).toList();
      
      // 네이티브 공유 기능 호출
      await platform.invokeMethod('shareFiles', {'filePaths': filePaths});
      
      // 선택 모드 종료
      _isSelectionMode = false;
      _selectedPhotos.clear();
      
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Error sharing photos: $e');
      return false;
    }
  }

  // 공개 썸네일 생성 메서드
  Future<Uint8List?> generateThumbnail(File imageFile) async {
    return await _generateThumbnail(imageFile);
  }

  // 사진 목록 새로고침
  Future<void> refreshPhotos() async {
    try {
      // 썸네일 캐시 초기화
      _thumbnailCache.clear();
      
      // 배치 로딩 상태 초기화
      _currentBatch = 0;
      _hasMorePhotos = true;
      
      // 폴더 목록 새로고침
      await loadFolders();
      
      debugPrint('사진 목록 새로고침 완료');
    } catch (e) {
      debugPrint('사진 목록 새로고침 실패: $e');
      _error = 'Error refreshing photos: $e';
      notifyListeners();
    }
  }
} 