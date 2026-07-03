import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

import 'blink_auth_screen.dart';
import 'face_recognition_service.dart';

class FaceEnrollmentScreen extends StatefulWidget {
  const FaceEnrollmentScreen({
    super.key,
    required this.userId,
    required this.emergencyContactEmail,
  });

  final String userId;
  final String? emergencyContactEmail;

  @override
  State<FaceEnrollmentScreen> createState() => _FaceEnrollmentScreenState();
}

class _FaceEnrollmentScreenState extends State<FaceEnrollmentScreen> {
  CameraController? _cameraController;
  FaceDetector? _faceDetector;
  Timer? _captureTimer;
  bool _isProcessing = false;
  bool _isCapturing = false;
  bool _isSaving = false;
  String _message = 'Tap start to enroll your face';
  final List<List<double>> _samples = [];

  static const int _requiredSamples = 5;

  @override
  void initState() {
    super.initState();
    _initFaceDetector();
    _initCamera();
  }

  void _initFaceDetector() {
    _faceDetector = FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: false,
        minFaceSize: 0.3,
        performanceMode: FaceDetectorMode.accurate,
      ),
    );
  }

  Future<void> _initCamera() async {
    await FaceRecognitionService.instance.initialize();

    final cameras = await availableCameras();
    final frontCamera = cameras.firstWhere(
      (camera) => camera.lensDirection == CameraLensDirection.front,
    );

    _cameraController = CameraController(
      frontCamera,
      ResolutionPreset.medium,
      imageFormatGroup: ImageFormatGroup.yuv420,
    );

    await _cameraController!.initialize();
    if (mounted) {
      setState(() {});
      _cameraController!.startImageStream(_processCameraImage);
    }
  }

  void _startEnrollment() {
    if (_isCapturing || _isSaving) {
      return;
    }

    _samples.clear();
    _isCapturing = true;
    _message = 'Hold still. Capturing face sample 1 of $_requiredSamples';
    _captureTimer?.cancel();
    setState(() {});
  }

  Future<void> _finishEnrollment() async {
    if (_samples.isEmpty) {
      return;
    }

    _isSaving = true;
    setState(() {
      _message = 'Saving enrolled face...';
    });

    final averagedEmbedding = List<double>.filled(
      FaceRecognitionService.embeddingSize,
      0,
    );

    for (final sample in _samples) {
      for (var i = 0; i < averagedEmbedding.length && i < sample.length; i++) {
        averagedEmbedding[i] += sample[i];
      }
    }

    for (var i = 0; i < averagedEmbedding.length; i++) {
      averagedEmbedding[i] /= _samples.length;
    }

    await FaceRecognitionService.instance.saveEnrollment(
      widget.userId,
      averagedEmbedding,
    );

    if (!mounted) {
      return;
    }

    setState(() {
      _isSaving = false;
      _isCapturing = false;
      _message = 'Face enrolled successfully';
    });

    await Future.delayed(const Duration(seconds: 1));
    if (mounted) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => BlinkAuthScreen(
            userId: widget.userId,
            emergencyContactEmail: widget.emergencyContactEmail,
          ),
        ),
      );
    }
  }

  void _processCameraImage(CameraImage image) async {
    if (!_isCapturing || _isProcessing || _isSaving) {
      return;
    }

    _isProcessing = true;

    try {
      final inputImage = _convertCameraImage(image);
      if (inputImage == null) {
        return;
      }

      final faces = await _faceDetector!.processImage(inputImage);
      if (faces.isEmpty) {
        if (mounted) {
          setState(() {
            _message = 'No face detected. Move closer to the camera.';
          });
        }
        return;
      }

      final embedding = await FaceRecognitionService.instance.extractEmbedding(
        cameraImage: image,
        face: faces.first,
      );
      if (embedding == null) {
        return;
      }

      _samples.add(embedding);

      if (_samples.length >= _requiredSamples) {
        await _finishEnrollment();
        return;
      }

      if (mounted) {
        setState(() {
          _message = 'Captured ${_samples.length} of $_requiredSamples samples';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = 'Enrollment error: $e';
        });
      }
    } finally {
      _isProcessing = false;
    }
  }

  InputImage? _convertCameraImage(CameraImage image) {
    final camera = _cameraController!.description;
    final rotation = InputImageRotationValue.fromRawValue(
      camera.sensorOrientation,
    );
    if (rotation == null) return null;

    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (format == null) return null;

    final allBytes = BytesBuilder(copy: false);
    for (final plane in image.planes) {
      allBytes.add(plane.bytes);
    }

    return InputImage.fromBytes(
      bytes: allBytes.takeBytes(),
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: image.planes[0].bytesPerRow,
      ),
    );
  }

  @override
  void dispose() {
    _captureTimer?.cancel();
    _cameraController?.stopImageStream();
    _cameraController?.dispose();
    _faceDetector?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          if (_cameraController != null &&
              _cameraController!.value.isInitialized)
            Center(child: CameraPreview(_cameraController!)),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Card(
                  color: Colors.black.withValues(alpha: 0.45),
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: const Icon(
                            Icons.face_retouching_natural,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text(
                            'Face enrollment',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 40,
            left: 0,
            right: 0,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Card(
                color: Colors.black.withValues(alpha: 0.55),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _message,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        'Look at the camera and capture a few steady samples.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: ElevatedButton(
                          onPressed:
                              _isCapturing || _isSaving ? null : _startEnrollment,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blue.shade800,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          child: const Text('Start face enrollment'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}