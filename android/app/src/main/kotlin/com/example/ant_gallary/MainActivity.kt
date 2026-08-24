package com.ant_revolution.ant_gallary

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import android.content.ContentResolver
import android.content.ContentUris
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Log
import java.io.File
import android.content.Intent
import android.app.Activity
import android.content.pm.PackageManager
import androidx.core.content.FileProvider
import android.app.RecoverableSecurityException
import android.content.IntentSender
import android.media.MediaScannerConnection
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class MainActivity : FlutterActivity() {
    private val STRINGS_CHANNEL = "app_strings_channel"
    private val FILE_OPS_CHANNEL = "com.ant_revolution.ant_gallary/file_operations"
    private val PERMISSION_EVENT_CHANNEL = "com.ant_revolution.ant_gallary/permission_events"
    
    // 삭제 동의 대화상자 요청 코드
    private val DELETE_REQUEST_CODE = 1001
    
    // 이벤트 싱크 객체
    private var permissionEventSink: EventChannel.EventSink? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        GeneratedPluginRegistrant.registerWith(flutterEngine)
        
        // 문자열 리소스 채널 설정
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STRINGS_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "getString") {
                val key = call.argument<String>("key")
                if (key != null) {
                    val resourceId = resources.getIdentifier(key, "string", packageName)
                    if (resourceId != 0) {
                        try {
                            // 문자열에 숫자 포맷 지정자가 있는지 확인
                            val formatString = resources.getString(resourceId)
                            
                            // 숫자 포맷팅이 필요한 문자열 처리 (delete_confirm, items, selected_items 등)
                            if ((key == "items" || 
                                 key == "selected_items" ||
                                 key == "delete_confirm") && 
                                call.hasArgument("arg1")) {
                                val count = call.argument<Int>("arg1") ?: 0
                                
                                try {
                                    // 로그로 디버깅 정보 출력
                                    Log.d("MainActivity", "Formatting string for $key with count: $count")
                                    Log.d("MainActivity", "Format string: $formatString")
                                    
                                    val formattedString = String.format(formatString, count)
                                    Log.d("MainActivity", "Result: $formattedString")
                                    
                                    result.success(formattedString)
                                } catch (e: Exception) {
                                    Log.e("MainActivity", "Error formatting string: ${e.message}")
                                    result.success(formatString.replace("%1\$d", count.toString()))
                                }
                                return@setMethodCallHandler
                            }
                            
                            // 에러 메시지 처리 (%1$s 포맷)
                            if ((key == "folder_selection_error" || 
                                 key == "directory_selection_error" || 
                                 key == "error_message" || 
                                 key == "cannot_load_image") && 
                                call.hasArgument("arg1")) {
                                val errorMsg = call.argument<String>("arg1") ?: ""
                                result.success(String.format(formatString, errorMsg))
                                return@setMethodCallHandler
                            }
                            
                            // 기본 문자열 반환
                            result.success(formatString)
                        } catch (e: Exception) {
                            // 예외 발생 시 원본 문자열 반환
                            result.success(resources.getString(resourceId))
                        }
                    } else {
                        result.error("RESOURCE_NOT_FOUND", "String resource not found: $key", null)
                    }
                } else {
                    result.error("INVALID_ARGUMENTS", "Key is required", null)
                }
            } else {
                result.notImplemented()
            }
        }
        
        // 파일 작업 채널 설정
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILE_OPS_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "deleteFile" -> {
                    val filePath = call.argument<String>("filePath")
                    if (filePath != null) {
                        deleteFiles(listOf(filePath), result)
                    } else {
                        result.error("INVALID_ARGUMENTS", "File path is required", null)
                    }
                }
                "deleteFiles" -> {
                    val filePaths = call.argument<List<String>>("filePaths")
                    if (filePaths != null && filePaths.isNotEmpty()) {
                        deleteFiles(filePaths, result)
                    } else {
                        result.error("INVALID_ARGUMENTS", "File paths are required", null)
                    }
                }
                "getPhotoDates" -> {
                    val folderPath = call.argument<String>("folderPath")
                    if (folderPath != null) {
                        Thread {
                            val dates = queryPhotoDates(folderPath)
                            runOnUiThread { result.success(dates) }
                        }.start()
                    } else {
                        result.error("INVALID_ARGUMENTS", "Folder path is required", null)
                    }
                }
                "scanFiles" -> {
                    val filePaths = call.argument<List<String>>("filePaths")
                    if (filePaths != null) {
                        Thread {
                            filePaths.forEach { scanFileBlocking(it) }
                            runOnUiThread { result.success(true) }
                        }.start()
                    } else {
                        result.error("INVALID_ARGUMENTS", "File paths are required", null)
                    }
                }
                "openFilesForDelete" -> {
                    val filePaths = call.argument<List<String>>("filePaths")
                    if (filePaths != null && filePaths.isNotEmpty()) {
                        try {
                            // 첫 번째 파일을 기준으로 Intent 생성
                            val file = File(filePaths[0])
                            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                // Android 10 이상에서는 ACTION_VIEW로 파일을 열어 사용자가 선택하도록 함
                                Intent(Intent.ACTION_VIEW).apply {
                                    val uri = getMediaStoreUriFromPath(file.absolutePath, context.contentResolver)
                                        ?: FileProvider.getUriForFile(
                                            context,
                                            "${context.packageName}.fileprovider",
                                            file
                                        )
                                    setDataAndType(uri, "image/*")
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                }
                            } else {
                                // Android 9 이하에서는 ACTION_EDIT을 사용하여 편집 모드로 열기
                                Intent(Intent.ACTION_EDIT).apply {
                                    val uri = FileProvider.getUriForFile(
                                        context,
                                        "${context.packageName}.fileprovider",
                                        file
                                    )
                                    setDataAndType(uri, "image/*")
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                    addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                                }
                            }
                            
                            // 사용자가 어떤 앱으로 열지 선택할 수 있는 대화상자 표시
                            val chooser = Intent.createChooser(intent, "파일을 열 앱 선택")
                            activity?.startActivity(chooser)
                            
                            // 성공적으로 인텐트를 시작했다면 성공 반환
                            result.success(true)
                        } catch (e: Exception) {
                            Log.e("MainActivity", "Error opening file in external app: ${e.message}")
                            result.error("OPEN_ERROR", "Error opening file: ${e.message}", null)
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "File paths are required", null)
                    }
                }
                "shareFiles" -> {
                    val filePaths = call.argument<List<String>>("filePaths")
                    if (filePaths != null && filePaths.isNotEmpty()) {
                        try {
                            shareFiles(filePaths, result)
                        } catch (e: Exception) {
                            Log.e("MainActivity", "Error sharing files: ${e.message}")
                            result.error("SHARE_ERROR", "Error sharing files: ${e.message}", null)
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "File paths are required", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        
        // 권한 이벤트 채널 설정
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, PERMISSION_EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    permissionEventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    permissionEventSink = null
                }
            })
    }
    
    // ---------------------------------------------------------------------
    // 파일 삭제
    //
    // 삭제 경로는 세 가지다.
    //  1) MediaStore에 색인되어 있고 우리 앱이 소유한 파일 -> 바로 삭제(대화상자 없음)
    //  2) MediaStore에 색인되어 있지만 다른 앱이 소유한 파일 -> 사용자 동의 대화상자 필요
    //  3) MediaStore에 아예 없는 파일 -> 미디어 스캔 후 재시도, 그래도 없으면 직접 삭제
    //
    // 이전 구현은 3번 경로에서 File.delete()의 반환값을 무시하고 항상 true를 돌려줬다.
    // 그래서 색인되지 않은 파일은 대화상자도 뜨지 않고 실제로 삭제되지도 않으면서
    // Flutter 쪽에는 성공으로 보고됐다.
    // ---------------------------------------------------------------------
    private data class ConsentRequest(val paths: List<String>, val intentSender: IntentSender)

    private var deleteResultCallback: MethodChannel.Result? = null
    private val deleteResults = LinkedHashMap<String, Boolean>()
    private val consentQueue = ArrayDeque<ConsentRequest>()
    private var pendingConsentPaths: List<String> = emptyList()

    private fun deleteFiles(filePaths: List<String>, result: MethodChannel.Result) {
        if (deleteResultCallback != null) {
            result.error("DELETE_BUSY", "Another delete request is already in progress", null)
            return
        }
        deleteResultCallback = result
        deleteResults.clear()
        consentQueue.clear()
        pendingConsentPaths = emptyList()

        Thread {
            val resolver = context.contentResolver
            val consentUris = mutableListOf<Uri>()
            val consentPaths = mutableListOf<String>()

            for (filePath in filePaths) {
                val file = File(filePath)
                if (!file.exists()) {
                    deleteResults[filePath] = true
                    continue
                }

                var uri = findMediaUri(file, resolver)
                if (uri == null) {
                    // 앱이 방금 복사한 파일 등 아직 색인되지 않은 경우: 스캔 후 재조회
                    scanFileBlocking(filePath)
                    uri = findMediaUri(file, resolver)
                }

                if (uri == null) {
                    // MediaStore에 없는 파일: 직접 삭제하되 반환값을 반드시 확인한다
                    val removed = try {
                        file.delete()
                    } catch (e: Exception) {
                        Log.e("MainActivity", "Direct delete failed for $filePath: ${e.message}")
                        false
                    }
                    deleteResults[filePath] = removed || !file.exists()
                    if (deleteResults[filePath] != true) {
                        Log.w("MainActivity", "Not in MediaStore and direct delete failed: $filePath")
                    }
                    continue
                }

                try {
                    val rows = resolver.delete(uri, null, null)
                    if (rows > 0 && !file.exists()) {
                        deleteResults[filePath] = true
                    } else {
                        // 행만 지워지고 파일이 남았거나, 아무것도 지워지지 않은 경우
                        consentUris.add(uri)
                        consentPaths.add(filePath)
                    }
                } catch (e: SecurityException) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        // Android 11+: createDeleteRequest로 묶어서 한 번에 동의를 받는다
                        consentUris.add(uri)
                        consentPaths.add(filePath)
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                               e is RecoverableSecurityException) {
                        // Android 10: createDeleteRequest가 없으므로 파일별로 동의를 받는다
                        consentQueue.add(
                            ConsentRequest(listOf(filePath), e.userAction.actionIntent.intentSender)
                        )
                    } else {
                        Log.e("MainActivity", "SecurityException deleting $filePath: ${e.message}")
                        deleteResults[filePath] = false
                    }
                } catch (e: Exception) {
                    Log.e("MainActivity", "Delete failed for $filePath: ${e.message}")
                    deleteResults[filePath] = false
                }
            }

            if (consentUris.isNotEmpty()) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    try {
                        val pendingIntent = MediaStore.createDeleteRequest(resolver, consentUris)
                        consentQueue.add(ConsentRequest(consentPaths.toList(), pendingIntent.intentSender))
                    } catch (e: Exception) {
                        Log.e("MainActivity", "createDeleteRequest failed: ${e.message}")
                        consentPaths.forEach { deleteResults[it] = false }
                    }
                } else {
                    consentPaths.forEach { deleteResults[it] = false }
                }
            }

            runOnUiThread { launchNextConsentRequest() }
        }.start()
    }

    // 대기 중인 사용자 동의 요청을 하나씩 순차적으로 띄운다
    private fun launchNextConsentRequest() {
        val request = consentQueue.removeFirstOrNull()
        if (request == null) {
            finishDelete()
            return
        }

        pendingConsentPaths = request.paths
        try {
            startIntentSenderForResult(request.intentSender, DELETE_REQUEST_CODE, null, 0, 0, 0, null)
        } catch (e: Exception) {
            Log.e("MainActivity", "Failed to start delete consent dialog: ${e.message}")
            request.paths.forEach { deleteResults[it] = false }
            pendingConsentPaths = emptyList()
            launchNextConsentRequest()
        }
    }

    private fun finishDelete() {
        val callback = deleteResultCallback ?: return
        deleteResultCallback = null

        val results = LinkedHashMap(deleteResults)
        deleteResults.clear()
        Log.d("MainActivity", "Delete finished: $results")
        callback.success(results)
    }

    // 파일 경로로 MediaStore URI 찾기
    //
    // Images 컬렉션만 조회하면 이미지로 색인되지 않은 파일을 놓친다.
    // Files 컬렉션을 조회한 뒤 MEDIA_TYPE에 맞는 URI로 변환한다.
    // (파일명으로 다시 찾는 예전 폴백은 동명이인 파일을 지울 위험이 있어 제거했다.)
    private fun findMediaUri(file: File, contentResolver: ContentResolver): Uri? {
        try {
            val collection = MediaStore.Files.getContentUri("external")
            contentResolver.query(
                collection,
                arrayOf(MediaStore.Files.FileColumns._ID, MediaStore.Files.FileColumns.MEDIA_TYPE),
                "${MediaStore.Files.FileColumns.DATA} = ?",
                arrayOf(file.absolutePath),
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val id = cursor.getLong(cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns._ID))
                    val mediaType = cursor.getInt(
                        cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.MEDIA_TYPE)
                    )
                    val base = when (mediaType) {
                        MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE ->
                            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                        MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO ->
                            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                        else -> collection
                    }
                    return ContentUris.withAppendedId(base, id)
                }
            }
            return null
        } catch (e: Exception) {
            Log.e("MainActivity", "Error getting MediaStore URI for ${file.absolutePath}: ${e.message}")
            return null
        }
    }

    private fun getMediaStoreUriFromPath(filePath: String, contentResolver: ContentResolver): Uri? =
        findMediaUri(File(filePath), contentResolver)

    // 폴더 안 사진들의 생성일(촬영일)을 MediaStore에서 한 번에 조회한다.
    //
    // 파일 시스템의 수정일(lastModified)은 복사/이동만 해도 바뀌기 때문에
    // 날짜별 묶음의 기준으로는 맞지 않다. DATE_TAKEN(EXIF 촬영 시각)을 우선 쓰고,
    // 없으면 DATE_ADDED(기기에 추가된 시각)를 쓴다.
    // 반환값은 "파일 경로 -> epoch 밀리초".
    private fun queryPhotoDates(folderPath: String): Map<String, Long> {
        val dates = HashMap<String, Long>()
        try {
            val normalized = folderPath.trimEnd('/')
            val projection = arrayOf(
                MediaStore.Images.Media.DATA,
                MediaStore.Images.Media.DATE_TAKEN,
                MediaStore.Images.Media.DATE_ADDED
            )

            // LIKE는 하위 폴더와 '_' 와일드카드까지 걸리므로 부모 경로를 다시 확인한다
            context.contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                "${MediaStore.Images.Media.DATA} LIKE ?",
                arrayOf("$normalized/%"),
                null
            )?.use { cursor ->
                val dataColumn = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATA)
                val takenColumn = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)
                val addedColumn = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_ADDED)

                while (cursor.moveToNext()) {
                    val filePath = cursor.getString(dataColumn) ?: continue
                    if (File(filePath).parent != normalized) continue

                    val taken = if (cursor.isNull(takenColumn)) 0L else cursor.getLong(takenColumn)
                    // DATE_TAKEN은 밀리초, DATE_ADDED는 초 단위다
                    val date = if (taken > 0L) taken else cursor.getLong(addedColumn) * 1000L
                    if (date > 0L) {
                        dates[filePath] = date
                    }
                }
            }

            Log.d("MainActivity", "Resolved ${dates.size} photo dates in $normalized")
        } catch (e: Exception) {
            Log.e("MainActivity", "Error querying photo dates for $folderPath: ${e.message}")
        }
        return dates
    }

    // 파일을 MediaStore에 색인한다(최대 3초 대기). 백그라운드 스레드에서만 호출할 것.
    private fun scanFileBlocking(filePath: String) {
        try {
            val latch = CountDownLatch(1)
            MediaScannerConnection.scanFile(context, arrayOf(filePath), null) { _, _ -> latch.countDown() }
            latch.await(3, TimeUnit.SECONDS)
        } catch (e: Exception) {
            Log.e("MainActivity", "Media scan failed for $filePath: ${e.message}")
        }
    }

    // 삭제 동의 대화상자 결과 처리
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)

        if (requestCode != DELETE_REQUEST_CODE) return

        val granted = resultCode == RESULT_OK
        Log.d("MainActivity", "Received delete permission result: granted=$granted")

        // 동의 여부가 아니라 실제로 파일이 사라졌는지로 성공을 판단한다
        pendingConsentPaths.forEach { deleteResults[it] = !File(it).exists() }
        pendingConsentPaths = emptyList()

        permissionEventSink?.success(mapOf(
            "event" to "delete_permission_result",
            "granted" to granted
        ))

        launchNextConsentRequest()
    }

    // 파일 공유 기능
    private fun shareFiles(filePaths: List<String>, result: MethodChannel.Result) {
        try {
            Log.d("MainActivity", "Sharing ${filePaths.size} files")
            
            val uris = mutableListOf<Uri>()
            
            // 파일 경로들을 URI로 변환
            for (filePath in filePaths) {
                val file = File(filePath)
                if (file.exists()) {
                    try {
                        // MediaStore URI 우선 시도
                        val mediaStoreUri = getMediaStoreUriFromPath(file.absolutePath, context.contentResolver)
                        if (mediaStoreUri != null) {
                            uris.add(mediaStoreUri)
                            Log.d("MainActivity", "Added MediaStore URI: $mediaStoreUri")
                        } else {
                            // FileProvider URI 사용
                            val fileProviderUri = FileProvider.getUriForFile(
                                context,
                                "${context.packageName}.fileprovider",
                                file
                            )
                            uris.add(fileProviderUri)
                            Log.d("MainActivity", "Added FileProvider URI: $fileProviderUri")
                        }
                    } catch (e: Exception) {
                        Log.e("MainActivity", "Error creating URI for file $filePath: ${e.message}")
                    }
                } else {
                    Log.w("MainActivity", "File does not exist: $filePath")
                }
            }
            
            if (uris.isEmpty()) {
                Log.e("MainActivity", "No valid files to share")
                result.error("NO_FILES", "No valid files to share", null)
                return
            }
            
            // 공유 Intent 생성
            val shareIntent = if (uris.size == 1) {
                // 단일 파일 공유
                Intent(Intent.ACTION_SEND).apply {
                    type = "image/*"
                    putExtra(Intent.EXTRA_STREAM, uris[0])
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            } else {
                // 다중 파일 공유
                Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                    type = "image/*"
                    putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            }
            
            // 공유 대화상자 표시
            val chooser = Intent.createChooser(shareIntent, "이미지 공유")
            activity?.startActivity(chooser)
            
            Log.d("MainActivity", "Successfully started share intent")
            result.success(true)
        } catch (e: Exception) {
            Log.e("MainActivity", "Error in shareFiles: ${e.message}")
            result.error("SHARE_ERROR", "Error sharing files: ${e.message}", null)
        }
    }
}
