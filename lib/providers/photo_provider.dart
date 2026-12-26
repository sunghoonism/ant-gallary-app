import 'dart:io';
import 'package:material_ui/material_ui.dart';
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
  // 폴더 전체 목록은 _allPhotos에 생성일 순으로 한 번만 정렬해 두고,
  // 화면에는 _photos에 담긴 분만 그린다. 스크롤할 때마다 이 목록을
  // 잘라 이어붙이므로 디렉토리를 다시 훑거나 재정렬하지 않는다.
  static const int _batchSize = 60;
  int _currentBatch = 0;
  bool _hasMorePhotos = true;
  List<File> _allPhotos = [];
  String? _loadedFolderPath;

  // 사진별 생성일(촬영일) 캐시.
  // 빌드 중에 파일 I/O를 하지 않도록 로딩 시점에 미리 채워 둔다.
  final Map<String, DateTime> _photoDates = {};

  // 지원하는 이미지 확장자
  static const List<String> _imageExtensions = ['.jpg', '.jpeg', '.png'];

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

  // 사진의 생성일(촬영일). 미리 캐시해 둔 값이므로 빌드 중에 불러도 안전하다.
  DateTime photoDate(File photo) =>
      _photoDates[photo.path] ?? DateTime.fromMillisecondsSinceEpoch(0);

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
      // Android 13+(API 33)은 READ_MEDIA_IMAGES, 그 이하는 READ_EXTERNAL_STORAGE를
      // 사용한다. permission_handler가 각각 Permission.photos / Permission.storage로
      // 매핑한다.
      //
      // 예전에 함께 요청하던 MANAGE_EXTERNAL_STORAGE(전체 파일 접근)는
      // 매니페스트에 선언도 없어 항상 거부됐고, 사진 조회와 삭제는
      // MediaStore로 처리하므로 필요하지 않아 제거했다.
      PermissionStatus mediaStatus = await Permission.photos.request();
      if (!mediaStatus.isGranted) {
        mediaStatus = await Permission.storage.request();
      }

      // 권한 없음
      if (!mediaStatus.isGranted) {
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
      // 썸네일로 쓸 최신 파일 하나만 찾으면 된다.
      // 전체 정렬을 하면 비교함수가 호출될 때마다 statSync()가 거듭 불려
      // 사진이 많은 폴더에서 시작이 느려진다. 한 번만 훑어서 최대값을 고른다.
      File thumbnailFile = files.first as File;
      DateTime latest = thumbnailFile.statSync().modified;

      for (final entity in files.skip(1)) {
        final File file = entity as File;
        final DateTime modified = file.statSync().modified;
        if (modified.isAfter(latest)) {
          latest = modified;
          thumbnailFile = file;
        }
      }

      return PhotoFolder(
        id: dirId,
        name: dirName,
        path: dir.path,
        thumbnailFile: thumbnailFile,
        lastModified: latest,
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

  // 폴더의 사진 로드
  //
  // reset=true면 폴더 전체 목록을 한 번 읽어 생성일 최신순으로 정렬해 두고
  // 첫 배치만 화면에 올린다. 이후 스크롤에 따른 추가 로딩은 정렬된 목록을
  // 잘라 쓰기만 하므로 디렉토리 재조회도, 재정렬도 없다.
  Future<void> loadPhotos(PhotoFolder folder, {bool reset = true}) async {
    // 다른 폴더의 목록이 남아 있으면 이어붙일 수 없으므로 다시 읽는다
    if (!reset && _loadedFolderPath == folder.path) {
      _appendNextBatch();
      return;
    }

    _currentBatch = 0;
    _hasMorePhotos = true;
    _photos = [];
    _allPhotos = [];
    _loadedFolderPath = folder.path;

    // 빌드 중 호출되는 것을 방지하기 위해 한 틱 지연
    await Future.microtask(() {});

    // 로딩 시작
    _setLoading(true);

    try {
      final Directory dir = Directory(folder.path);
      if (await dir.exists()) {
        final List<File> files = await dir
            .list()
            .where((entity) =>
                entity is File &&
                _imageExtensions.contains(
                    path.extension(entity.path).toLowerCase()))
            .cast<File>()
            .toList();

        // 생성일을 먼저 채워 두고 그 기준으로 정렬한다
        await _loadPhotoDates(folder.path, files);
        files.sort((a, b) => photoDate(b).compareTo(photoDate(a)));

        _allPhotos = files;
        _hasMorePhotos = _allPhotos.isNotEmpty;
      }
    } catch (e) {
      _error = 'Error loading photos: $e';
      debugPrint(_error);
    } finally {
      // 로딩 종료
      _setLoading(false);
    }

    // 최근 사진부터 첫 배치만 화면에 올린다
    _appendNextBatch();
  }

  // 정렬해 둔 전체 목록에서 다음 배치를 화면 목록에 이어붙인다 (파일 시스템 접근 없음)
  void _appendNextBatch() {
    final int startIndex = _currentBatch * _batchSize;
    if (startIndex >= _allPhotos.length) {
      _hasMorePhotos = false;
      notifyListeners();
      return;
    }

    final int endIndex = (startIndex + _batchSize).clamp(0, _allPhotos.length);
    final List<File> batchFiles = _allPhotos.sublist(startIndex, endIndex);

    _photos.addAll(batchFiles);
    _currentBatch++;
    _hasMorePhotos = endIndex < _allPhotos.length;

    // 백그라운드에서 썸네일 생성
    _generateThumbnailsInBackground(batchFiles);

    notifyListeners();
  }

  // 폴더 안 사진들의 생성일(촬영일)을 채운다.
  //
  // MediaStore의 DATE_TAKEN/DATE_ADDED를 한 번의 네이티브 호출로 받아오고,
  // 색인되지 않아 빠진 파일만 파일 수정일로 메운다.
  Future<void> _loadPhotoDates(String folderPath, List<File> files) async {
    try {
      final dynamic raw = await _fileOpsChannel.invokeMethod(
        'getPhotoDates',
        {'folderPath': folderPath},
      );
      if (raw is Map) {
        raw.forEach((key, value) {
          if (value is int && value > 0) {
            _photoDates[key.toString()] =
                DateTime.fromMillisecondsSinceEpoch(value);
          }
        });
      }
    } catch (e) {
      debugPrint('생성일 조회 실패: $e');
    }

    // MediaStore에 없는 파일은 수정일로 대체한다
    for (final file in files) {
      if (_photoDates.containsKey(file.path)) continue;
      try {
        _photoDates[file.path] = await file.lastModified();
      } catch (e) {
        _photoDates[file.path] = DateTime.fromMillisecondsSinceEpoch(0);
      }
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

  // 파일 작업 네이티브 채널
  static const MethodChannel _fileOpsChannel =
      MethodChannel('com.ant_revolution.ant_gallary/file_operations');

  // 네이티브에 삭제를 요청하고 경로별 성공 여부를 돌려받는다.
  // 여러 장을 한 번에 넘겨야 시스템 권한 대화상자도 한 번만 뜬다.
  Future<Map<String, bool>> _deletePaths(List<String> paths) async {
    final Map<String, bool> results = {};
    if (paths.isEmpty) return results;

    try {
      final dynamic raw = await _fileOpsChannel.invokeMethod(
        'deleteFiles',
        {'filePaths': paths},
      );
      if (raw is Map) {
        raw.forEach((key, value) => results[key.toString()] = value == true);
      }
    } catch (e) {
      debugPrint('플랫폼 채널 삭제 실패: $e');
    }

    // 네이티브가 결과를 주지 못한 경로는 실제 파일 존재 여부로 판단한다
    for (final photoPath in paths) {
      if (!results.containsKey(photoPath)) {
        results[photoPath] = !await File(photoPath).exists();
      }
    }

    return results;
  }

  // 사라진 사진을 메모리 상태(선택 목록, 사진 목록, 썸네일, 폴더)에서 제거
  void _removePhotoFromState(String photoPath) {
    _selectedPhotos.removeWhere((p) => p.path == photoPath);
    _photos.removeWhere((p) => p.path == photoPath);
    _allPhotos.removeWhere((p) => p.path == photoPath);
    _thumbnailCache.remove(photoPath);
    _photoDates.remove(photoPath);

    for (int i = 0; i < _folders.length; i++) {
      final folder = _folders[i];
      if (folder.photos.any((p) => p.path == photoPath)) {
        final updatedPhotos =
            folder.photos.where((p) => p.path != photoPath).toList();

        // 썸네일 업데이트
        final File? newThumbnail =
            updatedPhotos.isNotEmpty ? updatedPhotos.first : null;

        _folders[i] = folder.copyWith(
          photos: updatedPhotos,
          thumbnailFile: folder.thumbnailFile?.path == photoPath
              ? newThumbnail
              : folder.thumbnailFile,
        );
      }
    }
  }

  // 선택된 사진 삭제
  // 실제로 삭제된 사진만 목록에서 제거하고, 전부 성공했을 때만 true를 반환한다.
  Future<bool> deleteSelectedPhotos() async {
    if (_selectedPhotos.isEmpty) return false;

    final List<String> paths = _selectedPhotos.map((p) => p.path).toList();
    final Map<String, bool> results = await _deletePaths(paths);

    int failed = 0;
    for (final photoPath in paths) {
      if (results[photoPath] == true) {
        _removePhotoFromState(photoPath);
      } else {
        failed++;
        debugPrint('삭제 실패: $photoPath');
      }
    }

    // 선택 모드 종료
    _isSelectionMode = false;
    _selectedPhotos.clear();

    notifyListeners();
    return failed == 0;
  }

  // 선택된 사진 다른 폴더로 이동
  Future<bool> moveSelectedPhotos(String targetFolderPath) async {
    if (_selectedPhotos.isEmpty) return false;
    if (targetFolderPath.isEmpty) return false;

    bool success = true;

    try {
      // 대상 폴더 확인
      final Directory targetDir = Directory(targetFolderPath);
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }

      // 1) 먼저 전부 복사한다
      final List<String> sourcePaths = [];
      final Map<String, String> copiedTo = {};

      for (final photo in _selectedPhotos.toList()) {
        try {
          final File file = File(photo.path);
          if (!await file.exists()) {
            _removePhotoFromState(photo.path);
            continue;
          }

          // 같은 이름의 파일이 있으면 이름 변경
          final String fileName = path.basename(photo.path);
          String uniquePath = path.join(targetFolderPath, fileName);
          int count = 1;
          while (await File(uniquePath).exists()) {
            final String nameWithoutExtension =
                path.basenameWithoutExtension(fileName);
            final String extension = path.extension(fileName);
            uniquePath = path.join(
                targetFolderPath, '${nameWithoutExtension}_$count$extension');
            count++;
          }

          await file.copy(uniquePath);
          sourcePaths.add(photo.path);
          copiedTo[photo.path] = uniquePath;
        } catch (e) {
          debugPrint('Error copying photo: $e');
          success = false;
        }
      }

      // 2) 복사본을 MediaStore에 색인한다.
      //    색인해 두어야 다른 갤러리 앱에서도 보이고, 나중에 삭제도 정상 동작한다.
      if (copiedTo.isNotEmpty) {
        try {
          await _fileOpsChannel.invokeMethod(
            'scanFiles',
            {'filePaths': copiedTo.values.toList()},
          );
        } catch (e) {
          debugPrint('미디어 스캔 실패: $e');
        }
      }

      // 3) 원본은 한 번에 삭제한다 (권한 대화상자도 한 번만 표시된다)
      final Map<String, bool> deleteResults = await _deletePaths(sourcePaths);

      final List<String> rollbackPaths = [];
      for (final source in sourcePaths) {
        if (deleteResults[source] == true) {
          _removePhotoFromState(source);
        } else {
          // 원본을 지우지 못했으면 복사본을 되돌려 중복본이 남지 않게 한다
          success = false;
          debugPrint('원본 삭제 실패, 복사본 롤백: $source');
          rollbackPaths.add(copiedTo[source]!);
        }
      }

      if (rollbackPaths.isNotEmpty) {
        await _deletePaths(rollbackPaths);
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
      _allPhotos = [];
      _loadedFolderPath = null;
      _photoDates.clear();
      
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