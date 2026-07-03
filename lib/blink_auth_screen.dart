import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:url_launcher/url_launcher.dart';
import 'face_recognition_service.dart';
import 'home_screen.dart';

class BlinkAuthScreen extends StatefulWidget {
  const BlinkAuthScreen({
    super.key,
    required this.userId,
    this.emergencyContactEmail,
  });

  final String userId;
  final String? emergencyContactEmail;

  @override
  State<BlinkAuthScreen> createState() => _BlinkAuthScreenState();
}

class _BlinkAuthScreenState extends State<BlinkAuthScreen> {
  CameraController? _cameraController;
  FaceDetector? _faceDetector;
  Timer? _challengeTimer;
  bool _isProcessing = false;
  int _blinkCount = 0;
  int _failedAttempts = 0;
  bool _eyesWereClosed = false;
  bool _authenticated = false;
  bool _faceDetected = false;
  bool _challengeActive = false;
  bool _emailFallbackOpened = false;
  bool _identityVerified = false;
  bool _identityCheckRunning = false;
  String _message = "Show your face to start";

  static const int _requiredBlinks = 3;
  static const int _maxFailedAttempts = 3;
  static const Duration _challengeDuration = Duration(seconds: 20);

  @override
  void initState() {
    super.initState();
    _initCamera();
    _initFaceDetector();
  }

  void _initFaceDetector() {
    _faceDetector = FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: true,
        minFaceSize: 0.3,
        performanceMode: FaceDetectorMode.accurate,
      ),
    );
  }

  Future<void> _initCamera() async {
    await FaceRecognitionService.instance.initialize();

    final cameras = await availableCameras();
    final frontCamera = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.front,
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

  void _startChallenge() {
    if (_challengeActive || _authenticated) {
      return;
    }

    _challengeActive = true;
    _blinkCount = 0;
    _eyesWereClosed = false;
    _message = "Blink $_requiredBlinks times to unlock";

    _challengeTimer?.cancel();
    _challengeTimer = Timer(_challengeDuration, () {
      if (!mounted || _authenticated) {
        return;
      }

      _handleFailedAttempt("Time expired. Please try again.");
    });

    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _verifyIdentity(CameraImage image, Face face) async {
    if (_identityVerified || _identityCheckRunning) {
      return;
    }

    _identityCheckRunning = true;
    try {
      final currentUser = FirebaseAuth.instance.currentUser;
      if (currentUser == null) {
        return;
      }

      final embedding = await FaceRecognitionService.instance.extractEmbedding(
        cameraImage: image,
        face: face,
      );
      if (embedding == null) {
        return;
      }

      final isMatch = await FaceRecognitionService.instance.matchesEnrollment(
        userId: currentUser.uid,
        candidateEmbedding: embedding,
      );

      if (!mounted || _authenticated) {
        return;
      }

      if (isMatch) {
        _identityVerified = true;
        _startChallenge();
        setState(() {
          _message = 'Face matched. Blink $_requiredBlinks times to unlock';
        });
      } else {
        if (mounted) {
          setState(() {
            _message = 'Face does not match enrolled user.';
          });
        }
        _handleFailedAttempt('Face match failed.');
      }
    } catch (e) {
      debugPrint('Identity verification error: $e');
    } finally {
      _identityCheckRunning = false;
    }
  }

  Future<void> _handleFailedAttempt(String reason) async {
    _challengeTimer?.cancel();
    _challengeActive = false;
    _faceDetected = false;
    _blinkCount = 0;
    _eyesWereClosed = false;
    _failedAttempts++;

    if (!mounted || _authenticated) {
      return;
    }

    setState(() {
      if (_failedAttempts >= _maxFailedAttempts) {
        _message = "$_maxFailedAttempts failed attempts reached. Opening email fallback.";
      } else {
        _message = "$reason Attempt $_failedAttempts/$_maxFailedAttempts";
      }
    });

    if (_failedAttempts >= _maxFailedAttempts) {
      await _openEmailFallback();
      _failedAttempts = 0;
    }
  }

  Future<void> _openEmailFallback() async {
    if (_emailFallbackOpened) {
      return;
    }

    final currentUser = FirebaseAuth.instance.currentUser;
    final recipient = widget.emergencyContactEmail?.trim().isNotEmpty == true
        ? widget.emergencyContactEmail!.trim()
        : currentUser?.email;
    if (recipient == null || recipient.isEmpty) {
      if (mounted) {
        setState(() {
          _message = "No email address available for fallback.";
        });
      }
      return;
    }

    _emailFallbackOpened = true;

    final subject = Uri.encodeComponent('Jeevan Pramaan authentication alert');
    final body = Uri.encodeComponent(
      'Face authentication failed 3 times on the device. Please check this account and verify the user if needed.',
    );
    final emailUri = Uri.parse('mailto:$recipient?subject=$subject&body=$body');

    if (await canLaunchUrl(emailUri)) {
      await launchUrl(emailUri);
    } else if (mounted) {
      setState(() {
        _message = 'Email app not available on this device.';
      });
    }

    _emailFallbackOpened = false;
  }

  void _processCameraImage(CameraImage image) async {
    if (_isProcessing || _authenticated) return;
    _isProcessing = true;

    try {
      final inputImage = _convertCameraImage(image);
      if (inputImage == null) {
        _isProcessing = false;
        return;
      }

      final faces = await _faceDetector!.processImage(inputImage);

      if (faces.isNotEmpty) {
        if (!_faceDetected) {
          _faceDetected = true;
        }

        await _verifyIdentity(image, faces.first);

        if (!_identityVerified) {
          _isProcessing = false;
          return;
        }

        final face = faces.first;
        final leftEye = face.leftEyeOpenProbability ?? 1.0;
        final rightEye = face.rightEyeOpenProbability ?? 1.0;

        final eyesClosed = leftEye < 0.3 && rightEye < 0.3;
        final eyesOpen = leftEye > 0.7 && rightEye > 0.7;

        if (eyesClosed && !_eyesWereClosed) {
          _eyesWereClosed = true;
        } else if (eyesOpen && _eyesWereClosed) {
          _eyesWereClosed = false;
          _blinkCount++;

          setState(() {
            if (_blinkCount >= _requiredBlinks) {
              _authenticated = true;
              _challengeTimer?.cancel();
              _message = "✅ Authenticated!";
            } else {
              _message = "Blink ${_requiredBlinks - _blinkCount} more time(s)";
            }
          });

          if (_blinkCount >= _requiredBlinks) {
            await Future.delayed(const Duration(seconds: 1));
            if (mounted) {
              Navigator.pushReplacement(
                context,
                MaterialPageRoute(
                  builder: (_) => HomeScreen(
                    userId: widget.userId,
                    emergencyContactEmail: widget.emergencyContactEmail,
                  ),
                ),
              );
            }
          }
        }
      } else if (_faceDetected) {
        _faceDetected = false;
        _challengeTimer?.cancel();
        _identityVerified = false;
        if (mounted && !_authenticated) {
          setState(() {
            _message = 'Face lost. Show your face again to continue.';
          });
        }
      }
    } catch (e) {
      debugPrint("Error: $e");
    }

    _isProcessing = false;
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
    _challengeTimer?.cancel();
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
            bottom: 60,
            left: 0,
            right: 0,
            child: Column(
              children: [
                Text(
                  _message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    backgroundColor: Colors.black54,
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(_requiredBlinks, (index) {
                    return Container(
                      margin: const EdgeInsets.symmetric(horizontal: 8),
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: index < _blinkCount
                            ? Colors.green
                            : Colors.white38,
                      ),
                    );
                  }),
                ),
                const SizedBox(height: 20),
                TextButton(
                  onPressed: _openEmailFallback,
                  child: const Text(
                    'Send email fallback',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}