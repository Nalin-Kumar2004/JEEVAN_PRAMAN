import 'dart:convert';
import 'dart:math';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

class FaceRecognitionService {
  FaceRecognitionService._();

  static final FaceRecognitionService instance = FaceRecognitionService._();

  static const int inputSize = 112;
  static const int embeddingSize = 192;
  static const String modelAssetPath = 'assets/models/mobilefacenet.tflite';

  Interpreter? _interpreter;
  bool _isInitialized = false;

  Future<void> initialize() async {
    if (_isInitialized) {
      return;
    }

    _interpreter = await Interpreter.fromAsset(modelAssetPath);
    _isInitialized = true;
  }

  bool get isInitialized => _isInitialized;

  Future<void> saveEnrollment(String userId, List<double> embedding) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_embeddingKey(userId), jsonEncode(embedding));
  }

  Future<List<double>?> loadEnrollment(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_embeddingKey(userId));
    if (stored == null || stored.isEmpty) {
      return null;
    }

    final decoded = jsonDecode(stored) as List<dynamic>;
    return decoded.map((value) => (value as num).toDouble()).toList();
  }

  Future<bool> hasEnrollment(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.containsKey(_embeddingKey(userId));
  }

  Future<void> clearEnrollment(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_embeddingKey(userId));
  }

  Future<List<double>?> extractEmbedding({
    required CameraImage cameraImage,
    required Face face,
  }) async {
    if (!_isInitialized || _interpreter == null) {
      throw StateError('FaceRecognitionService is not initialized.');
    }

    final rgbImage = _convertCameraImageToRgb(cameraImage);
    final croppedFace = _cropFace(rgbImage, face.boundingBox);
    if (croppedFace == null) {
      return null;
    }

    final resizedFace = img.copyResize(
      croppedFace,
      width: inputSize,
      height: inputSize,
      interpolation: img.Interpolation.linear,
    );

    final input = List.generate(
      1,
      (_) => List.generate(
        inputSize,
        (_) => List.generate(inputSize, (_) => List.filled(3, 0.0)),
      ),
    );

    for (var y = 0; y < inputSize; y++) {
      for (var x = 0; x < inputSize; x++) {
        final pixel = resizedFace.getPixel(x, y);
        input[0][y][x][0] = (pixel.r - 128.0) / 128.0;
        input[0][y][x][1] = (pixel.g - 128.0) / 128.0;
        input[0][y][x][2] = (pixel.b - 128.0) / 128.0;
      }
    }

    final output = List.generate(1, (_) => List.filled(embeddingSize, 0.0));
    _interpreter!.run(input, output);

    return output.first.map((value) => value.toDouble()).toList();
  }

  Future<bool> matchesEnrollment({
    required String userId,
    required List<double> candidateEmbedding,
    double threshold = 0.7,
  }) async {
    final enrolledEmbedding = await loadEnrollment(userId);
    if (enrolledEmbedding == null || enrolledEmbedding.isEmpty) {
      return false;
    }

    final similarity = _cosineSimilarity(enrolledEmbedding, candidateEmbedding);
    return similarity >= threshold;
  }

  String _embeddingKey(String userId) => 'face_embedding_$userId';

  double _cosineSimilarity(List<double> a, List<double> b) {
    final length = min(a.length, b.length);
    double dot = 0;
    double normA = 0;
    double normB = 0;

    for (var i = 0; i < length; i++) {
      dot += a[i] * b[i];
      normA += a[i] * a[i];
      normB += b[i] * b[i];
    }

    final denominator = sqrt(normA) * sqrt(normB);
    if (denominator == 0) {
      return 0;
    }

    return dot / denominator;
  }

  img.Image _convertCameraImageToRgb(CameraImage image) {
    final width = image.width;
    final height = image.height;
    final rgbImage = img.Image(width: width, height: height);

    final yPlane = image.planes[0];
    final uPlane = image.planes[1];
    final vPlane = image.planes[2];

    final yBuffer = yPlane.bytes;
    final uBuffer = uPlane.bytes;
    final vBuffer = vPlane.bytes;

    final yRowStride = yPlane.bytesPerRow;
    final uRowStride = uPlane.bytesPerRow;
    final vRowStride = vPlane.bytesPerRow;
    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final yIndex = y * yRowStride + x;
        final uvIndex = (y ~/ 2) * uRowStride + (x ~/ 2) * uPixelStride;
        final vvIndex = (y ~/ 2) * vRowStride + (x ~/ 2) * vPixelStride;

        final yp = yBuffer[yIndex].toDouble();
        final up = uBuffer[uvIndex].toDouble() - 128.0;
        final vp = vBuffer[vvIndex].toDouble() - 128.0;

        var r = yp + 1.402 * vp;
        var g = yp - 0.344136 * up - 0.714136 * vp;
        var b = yp + 1.772 * up;

        r = r.clamp(0, 255);
        g = g.clamp(0, 255);
        b = b.clamp(0, 255);

        rgbImage.setPixelRgba(x, y, r.toInt(), g.toInt(), b.toInt(), 255);
      }
    }

    return rgbImage;
  }

  img.Image? _cropFace(img.Image image, Rect boundingBox) {
    final left = boundingBox.left.round().clamp(0, image.width - 1);
    final top = boundingBox.top.round().clamp(0, image.height - 1);
    final right = boundingBox.right.round().clamp(0, image.width);
    final bottom = boundingBox.bottom.round().clamp(0, image.height);

    final cropWidth = right - left;
    final cropHeight = bottom - top;
    if (cropWidth <= 0 || cropHeight <= 0) {
      return null;
    }

    return img.copyCrop(
      image,
      x: left,
      y: top,
      width: cropWidth,
      height: cropHeight,
    );
  }
}