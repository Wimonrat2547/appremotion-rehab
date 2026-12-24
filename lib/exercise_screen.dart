import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mp_pose_landmarker/flutter_mp_pose_landmarker.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:video_player/video_player.dart';

import '../api_config.dart';
import '../chat.dart';
import '../exercise_prescription.dart';

class ExerciseScreen extends StatefulWidget {
  final List<ExercisePrescription> prescriptions;
  final VoidCallback? onComplete;
  final Function(int)? onExerciseFinished;
  final String patientId;
  final String patientName;
  final int initialIndex;
  final int initialSet;
  final int initialRep;
  final int initialSeconds;

  const ExerciseScreen({
    super.key,
    required this.prescriptions,
    this.onComplete,
    this.onExerciseFinished,
    this.patientId = '1',
    this.patientName = 'ผู้ป่วย',
    this.initialIndex = 0,
    this.initialSet = 0,
    this.initialRep = 0,
    this.initialSeconds = 0,
  });

  @override
  State<ExerciseScreen> createState() => _ExerciseScreenState();
}

class _ExerciseScreenState extends State<ExerciseScreen> {
  // EXERCISE GROUP INDEX: 12 ท่า / 5 กลุ่ม (อ้างอิง Pose_Type)
  // GROUP 1: BALANCE_STEP (3 ท่า)
  //   heel_toe_walking, gait_toe_walk, calf_raises
  // GROUP 2: CALF_RAISE (2 ท่า)
  //   heel_raise, toe_raise
  // GROUP 3: KNEE_BEND (3 ท่า)
  //   hamstring_curls, standing_knee_raise, seated_knee_extensions
  // GROUP 4: LEG_RAISE (2 ท่า)
  //   side_leg_raise, step_touch
  // GROUP 5: SQUAT_SIT (2 ท่า)
  //   sit_to_stand, squat

  DateTime? _exerciseStartTime; // ตัวแปรเก็บเวลาเริ่มทำแต่ละท่า
  int _accumulatedSeconds = 0;
  StreamSubscription<PoseLandMarker>? _poseSubscription;
  List<PoseLandmarkPoint> _landmarks = [];
  bool _personDetected = false;

  int currentExerciseIndex = 0;
  ExercisePrescription get prescription =>
      widget.prescriptions[currentExerciseIndex];

  late FlutterTts _flutterTts;
  String _lastSpokenMessage = '';

  int get targetRep =>
      prescription.targetReps > 0 ? prescription.targetReps : 10;
  int get targetSet => prescription.targetSets;
  int get holdTargetSeconds => 10;

  String currentLeg = 'ซ้าย';
  int currentRep = 0;
  int completedSets = 0;

  int _wrongSideFrames = 0;
  static const int _wrongSideThreshold = 15;
  bool _wrongSideAlerted = false;
  bool _hasReturnedToStart = false;

  // ท่านั่งเหยียดเข่า ต้องงอเข่ากลับสู่ท่าเริ่มต้นก่อน จึงอนุญาตให้เหยียดและเริ่มจับเวลา
  bool _seatedKneeReadyForExtension = false;
  static const double _seatedKneeStartAngle = 125.0;
  static const double _seatedKneeExtendedAngle = 145.0;

  bool _isWaitingForTurnAround = false;
  bool _hasResumedWalkingAfterTurn = false;

  Timer? _holdTimer;
  int _holdSeconds = 0;
  bool _isHoldingCorrectPose = false;

  bool _hasSteppedOut = false;
  bool _isResting = false;
  bool _exerciseCompleted = false;

  bool _isWatchingInstruction = true;
  bool _exerciseReady = false;

  VideoPlayerController? _videoController;
  bool _videoFinished = false;
  bool _videoLoading = true;
  String? _videoErrorMessage;

  String feedbackMessage = 'กำลังตรวจจับท่าทาง...';
  String warningMessage = '';

  //พิกัดข้อเท้า
  double? _lastAnkleX;
  DateTime? _lastStepTime;
  int _stableFrameCount = 0;
  double? _baselineAnkleY;
  double? _baselineToeY;
  bool _hasHeelRaised = false;
  bool _hasToeRaised = false;
  bool _hasSquatted = false;
  bool _hasStoodUpForSitToStand = false;

  bool _hasStartedWalking = false;
  //ค่าเฉลี่ยมุมสะโพก
  double _getAverageHipAngle() {
    if (_landmarks.length < 33) return 0;
    double leftHipAngle = _calculateAngle(
      _landmarks[11],
      _landmarks[23],
      _landmarks[25],
    );
    double rightHipAngle = _calculateAngle(
      _landmarks[12],
      _landmarks[24],
      _landmarks[26],
    );
    return (leftHipAngle + rightHipAngle) / 2;
  }

  //ค่าเฉลี่ยมุมหัวเข่า
  double _getAverageKneeAngle() {
    if (_landmarks.length < 33) return 0;
    double leftKneeAngle = _calculateAngle(
      _landmarks[23],
      _landmarks[25],
      _landmarks[27],
    );
    double rightKneeAngle = _calculateAngle(
      _landmarks[24],
      _landmarks[26],
      _landmarks[28],
    );
    return (leftKneeAngle + rightKneeAngle) / 2;
  }

  //เช็กท่าทางตอนนั่งและตอนยืน
  bool _isSittingOnChair() {
    double hipAngle = _getAverageHipAngle();
    double kneeAngle = _getAverageKneeAngle();
    return hipAngle < 140 && kneeAngle < 140;
  }

  bool _isStandingUp() {
    double hipAngle = _getAverageHipAngle();
    double kneeAngle = _getAverageKneeAngle();
    return hipAngle > 150 && kneeAngle > 150;
  }

  // GROUP 1: BALANCE_STEP (3 ท่า)
  // heel_toe_walking, gait_toe_walk, calf_raises

  bool _isWalkingOrGaitExercise() {
    final name = prescription.exerciseName.toLowerCase();
    final pType = prescription.poseType.toLowerCase();
    return name.contains('heel_toe_walking') ||
        name.contains('gait_toe_walk') ||
        name.contains('calf_raises') ||
        pType == 'balance_step';
  }

  // GROUP 2: CALF_RAISE (2 ท่า)
  // heel_raise, toe_raise
  // แยกด้วย Exercise_Name

  bool _isCalfRaiseExercise() {
    final name = prescription.exerciseName.toLowerCase();
    return name == 'heel_raise' || name.contains('เขย่งปลายเท้า');
  }

  bool _isToeRaiseExercise() {
    final name = prescription.exerciseName.toLowerCase();
    return name == 'toe_raise' ||
        name.contains('เขย่งส้นเท้า') ||
        name.contains('กระดกปลายเท้า');
  }

  // GROUP 3: KNEE_BEND (3 ท่า)
  // hamstring_curls, standing_knee_raise, seated_knee_extensions
  // ใช้เงื่อนไขตรวจจับร่วมกันบางส่วน แต่แยกชนิดด้วย Exercise_Name
  //เช็กมุมหัวเข่า
  double _getLeftKneeAngle() => _landmarks.length < 33
      ? 0
      : _calculateAngle(_landmarks[23], _landmarks[25], _landmarks[27]);
  double _getRightKneeAngle() => _landmarks.length < 33
      ? 0
      : _calculateAngle(_landmarks[24], _landmarks[26], _landmarks[28]);
  //เช็กงอเข่า
  bool _isLeftKneeFlexed() => _landmarks.length < 33
      ? false
      : _calculateAngle(_landmarks[23], _landmarks[25], _landmarks[27]) <= 155;
  bool _isRightKneeFlexed() => _landmarks.length < 33
      ? false
      : _calculateAngle(_landmarks[24], _landmarks[26], _landmarks[28]) <= 155;
  //เช็กท่านั่ง
  bool isSeatedPosture() {
    if (_landmarks.length < 33) return false;

    // ต้องเห็นสะโพก เข่า และข้อเท้าทั้งสองข้างพอสำหรับประเมินท่านั่ง
    final requiredLandmarks = [23, 24, 25, 26, 27, 28];
    for (final index in requiredLandmarks) {
      if (_landmarks[index].presence < 0.2) return false;
    }

    return _isSittingOnChair();
  }

  // GROUP 4: LEG_RAISE (2 ท่า)
  // side_leg_raise, step_touch
  //เช็กการกางขาออกด้านข้าง
  bool _isLeftLegAbducted() {
    if (_landmarks.length < 33) return false;
    double kneeAngle = _calculateAngle(
      _landmarks[23],
      _landmarks[25],
      _landmarks[27],
    );
    if (kneeAngle < 135) return false;
    final leftAnkle = _landmarks[27];
    final leftHip = _landmarks[23];
    final rightHip = _landmarks[24];
    double hipWidth = (leftHip.x - rightHip.x).abs();
    if (hipWidth == 0) hipWidth = 0.1;
    return (leftAnkle.x - leftHip.x).abs() > (hipWidth * 1.1);
  }

  bool _isRightLegAbducted() {
    if (_landmarks.length < 33) return false;
    double kneeAngle = _calculateAngle(
      _landmarks[24],
      _landmarks[26],
      _landmarks[28],
    );
    if (kneeAngle < 135) return false;
    final rightAnkle = _landmarks[28];
    final leftHip = _landmarks[23];
    final rightHip = _landmarks[24];
    double hipWidth = (leftHip.x - rightHip.x).abs();
    if (hipWidth == 0) hipWidth = 0.1;
    return (rightAnkle.x - rightHip.x).abs() > (hipWidth * 1.1);
  }

  //เช็กการก้าวเท้า
  bool _isLeftStepTouch() {
    if (_landmarks.length < 33) return false;
    final leftAnkle = _landmarks[27];
    final rightAnkle = _landmarks[28];
    final leftHip = _landmarks[23];
    final rightHip = _landmarks[24];
    double hipWidth = (leftHip.x - rightHip.x).abs();
    if (hipWidth == 0) hipWidth = 0.1;
    return (leftAnkle.x - rightAnkle.x).abs() > (hipWidth * 1.2);
  }

  bool _isRightStepTouch() {
    if (_landmarks.length < 33) return false;
    final leftAnkle = _landmarks[27];
    final rightAnkle = _landmarks[28];
    final leftHip = _landmarks[23];
    final rightHip = _landmarks[24];
    double hipWidth = (leftHip.x - rightHip.x).abs();
    if (hipWidth == 0) hipWidth = 0.1;
    return (rightAnkle.x - leftAnkle.x).abs() > (hipWidth * 1.2);
  }

  // GROUP 5: SQUAT_SIT (2 ท่า)
  // sit_to_stand, squat
  //เช็กท่าสควอท
  bool _isSquatExercise() {
    final name = prescription.exerciseName.toLowerCase();
    return name.contains('squat') || name.contains('สควอท');
  }

  //ท่าเขย่ง/กระดกเท้า
  bool _isProperDistanceForCalfOrToe() {
    if (_landmarks.length < 33) return false;
    final nose = _landmarks[0];
    final leftAnkle = _landmarks[27];
    final rightAnkle = _landmarks[28];
    final leftShoulder = _landmarks[11];
    final rightShoulder = _landmarks[12];
    //เช็กความชัดเจนของจุด
    if (nose.presence < 0.4 ||
        (leftAnkle.presence < 0.4 && rightAnkle.presence < 0.4)) {
      return false;
    }
    //เช็กขอบเขตหน้าจอ
    double avgAnkleY = (leftAnkle.y + rightAnkle.y) / 2;
    if (nose.y < 0.02 || avgAnkleY > 0.98) return false;
    //เช็กมุมกล้องว่ายืนหันหน้าหรือหันข้าง
    double shoulderWidth = (leftShoulder.x - rightShoulder.x).abs();
    if (shoulderWidth > 0.15) {
      return false;
    }
    return true;
  }

  //จุดเริ่มต้น
  @override
  void initState() {
    super.initState();
    currentExerciseIndex = widget.initialIndex;
    completedSets = widget.initialSet;
    currentRep = widget.initialRep;
    _accumulatedSeconds = widget.initialSeconds;
    _exerciseStartTime = DateTime.now();
    _startEverything();
  }

  Future<void> _startEverything() async {
    await _initTts();
    _startPoseDetection();

    if (widget.initialSet > 0 || widget.initialRep > 0) {
      String thaiName = _getThaiExerciseName(prescription.exerciseName);
      setState(() {
        _isWatchingInstruction = false;
        _exerciseReady = true;
        _videoFinished = true;
        _hasReturnedToStart = false;
        _isWaitingForTurnAround = false;
        feedbackMessage =
            'ทำต่อจากเดิม: ท่า $thaiName (เซตที่ ${completedSets + 1}, ครั้งที่ $currentRep)';
        warningMessage = 'เตรียมพร้อมทำต่อ';
      });

      await _speak(
        'ยินดีต้อนรับกลับมาค่ะ มาทำต่อจากเดิมกันนะคะ เริ่มจากท่า $thaiName ต่อได้เลยค่ะ',
        force: true,
      );
    } else {
      _initializeVideo();
    }
  }

  //ตั้งค่าระบบเสียง
  Future<void> _initTts() async {
    _flutterTts = FlutterTts();
    await _flutterTts.setLanguage('th-TH');
    await _flutterTts.setSpeechRate(0.5);
    await _flutterTts.setVolume(1.0);
    await _flutterTts.awaitSpeakCompletion(true);
  }

  //สั่งให้แอปพูดออกเสียง
  Future<void> _speak(String text, {bool force = false}) async {
    if (text.isEmpty) return;
    if (!force && text == _lastSpokenMessage) return;
    _lastSpokenMessage = text;
    await _flutterTts.stop();
    await Future.delayed(const Duration(milliseconds: 100));
    await _flutterTts.speak(text);
  }

  String _getThaiExerciseName(String englishName) {
    String name = englishName.toLowerCase();
    String pType = prescription.poseType.toLowerCase();

    if (name.contains('heel-toe walking') || name.contains('heel_toe')) {
      return 'ท่าเดินวางส้นต่อปลายเท้า';
    } else if (name.contains('gait toe walk') ||
        name.contains('gait') ||
        name.contains('toe_walk')) {
      return 'ท่าเดินตรงด้วยปลายเท้า';
    } else if (name.contains('calf_raises')) {
      return 'ท่าเดินตรงด้วยส้นเท้า';
    } else if (name.contains('calf_raise') || name.contains('heel_raise')) {
      return 'ท่าเขย่งปลายเท้า';
    } else if (name.contains('sit_to_stand') || name.contains('ลุกยืน')) {
      return 'ท่าลุกยืนและนั่งลงบนเก้าอี้';
    } else if (name.contains('squat') ||
        name.contains('สควอท') ||
        pType.contains('squat_sit')) {
      return 'ท่าสควอท';
    } else if (_isToeRaiseExercise()) {
      return 'เขย่งส้นเท้า';
    } else if (_isCalfRaiseExercise()) {
      return 'เขย่งปลายเท้า';
    } else if (name.contains('seated') ||
        name.contains('knee_extensions') ||
        name.contains('เหยียดเข่า')) {
      return 'ท่านั่งเหยียดเข่า';
    } else if (name.contains('side') ||
        name.contains('leg') ||
        name.contains('กางขา') ||
        name.contains('ด้านข้าง')) {
      return 'ท่ายืดขาไปด้านข้าง';
    } else if (name.contains('step') ||
        name.contains('touch') ||
        name.contains('ก้าว') ||
        name.contains('ชิด')) {
      return 'ท่าก้าวชิด';
    } else if (name.contains('back') ||
        name.contains('hamstring') ||
        name.contains('curls') ||
        name.contains('ด้านหลัง')) {
      return 'ท่างอขาไปด้านหลัง';
    } else if (name.contains('front') ||
        name.contains('knee') ||
        name.contains('standing')) {
      return 'ท่างอขาไปด้านหน้า';
    }
    return prescription.exerciseName;
  }

  Future<void> _initializeVideo() async {
    String exerciseName = prescription.exerciseName.toLowerCase();
    String videoAsset = 'assets/videos/standing_knee_raise.mp4';

    if (exerciseName.contains('heel-toe walking') ||
        exerciseName.contains('heel_toe')) {
      videoAsset = 'assets/videos/heel_toe_walking.mp4';
    } else if (exerciseName.contains('gait') ||
        exerciseName.contains('toe_walk')) {
      videoAsset = 'assets/videos/gait_toe_walk.mp4';
    } else if (exerciseName.contains('calf_raises') ||
        exerciseName.contains('calf_raises')) {
      videoAsset = 'assets/videos/calf_raises.mp4';
    } else if (exerciseName.contains('sit_to_stand') ||
        exerciseName.contains('ลุกยืน')) {
      videoAsset = 'assets/videos/sit_to_stand.mp4';
    } else if (_isSquatExercise()) {
      videoAsset = 'assets/videos/squat.mp4';
    } else if (exerciseName.contains('seated') ||
        exerciseName.contains('knee_extensions')) {
      videoAsset = 'assets/videos/seated_knee_extensions.mp4';
    } else if (_isToeRaiseExercise()) {
      videoAsset = 'assets/videos/toe_raise.mp4';
    } else if (_isCalfRaiseExercise()) {
      videoAsset = 'assets/videos/heel_raise.mp4';
    } else if (exerciseName.contains('back') ||
        exerciseName.contains('hamstring')) {
      videoAsset = 'assets/videos/hamstring_curls.mp4';
    } else if (exerciseName.contains('side') ||
        exerciseName.contains('ด้านข้าง')) {
      videoAsset = 'assets/videos/side_leg_raise.mp4';
    } else if (exerciseName.contains('step') || exerciseName.contains('ชิด')) {
      videoAsset = 'assets/videos/step_touch.mp4';
    }

    if (_videoController != null) {
      final oldController = _videoController;
      _videoController = null;
      try {
        oldController?.removeListener(_onVideoProgress);
        await oldController?.dispose();
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _videoLoading = true;
        _videoErrorMessage = null;
        _videoFinished = false;
        _isWatchingInstruction = true;
        _exerciseReady = false;
        _hasStoodUpForSitToStand = false;
        _hasSquatted = false;
        _hasHeelRaised = false;
        _baselineAnkleY = null;
        _hasToeRaised = false;
        _baselineToeY = null;
        _stableFrameCount = 0;
        _lastAnkleX = null;
        _hasStartedWalking = false;
        _isWaitingForTurnAround = false;
        _hasResumedWalkingAfterTurn = false;
      });
    }

    final controller = VideoPlayerController.asset(videoAsset);
    _videoController = controller;

    try {
      await controller.initialize().timeout(const Duration(seconds: 10));
      if (!mounted) return;

      await controller.setLooping(false);
      controller.addListener(_onVideoProgress);

      setState(() {
        _videoLoading = false;
        _videoErrorMessage = null;
      });

      await controller.seekTo(Duration.zero);
      await controller.play();
    } catch (e) {
      debugPrint('Video initialization failed: $e');
      if (!mounted) return;

      setState(() {
        _videoLoading = false;
        _videoErrorMessage = 'เปิดวิดีโอสอนไม่ได้: $videoAsset';
      });
    }
  }

  void _onVideoProgress() {
    if (_videoController == null ||
        !_videoController!.value.isInitialized ||
        _videoFinished) {
      return;
    }

    final position = _videoController!.value.position;
    final duration = _videoController!.value.duration;

    if (duration > Duration.zero &&
        position >= duration - const Duration(milliseconds: 200)) {
      _videoFinished = true;
      _finishInstructionVideo();
      _exerciseStartTime = DateTime.now();
    }
  }

  Future<void> _finishInstructionVideo() async {
    if (!mounted) return;

    final controllerToDispose = _videoController;
    _videoController = null;
    try {
      controllerToDispose?.removeListener(_onVideoProgress);
      await controllerToDispose?.pause();
      await controllerToDispose?.dispose();
    } catch (_) {}

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    setState(() {
      _isWatchingInstruction = false;
      _exerciseReady = true;
      _hasReturnedToStart = false;
      _isWaitingForTurnAround = false;
      _exerciseStartTime = DateTime.now();
      feedbackMessage = 'เริ่มทำท่า $thaiName ได้เลยค่ะ';
      warningMessage = 'พร้อมแล้วเริ่มทำได้เลย';
    });

    await _speak(
      'ดูวิดีโอตัวอย่างจบแล้วค่ะ เริ่มทำท่า $thaiName ได้เลยค่ะ',
      force: true,
    );
  }

  Future<void> _startExerciseWithoutVideo() async {
    if (!mounted) return;

    final controllerToDispose = _videoController;
    _videoController = null;
    try {
      controllerToDispose?.removeListener(_onVideoProgress);
      await controllerToDispose?.pause();
      await controllerToDispose?.dispose();
    } catch (_) {}

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    setState(() {
      _isWatchingInstruction = false;
      _exerciseReady = true;
      _videoFinished = true;
      _hasReturnedToStart = false;
      _isWaitingForTurnAround = false;
      _exerciseStartTime = DateTime.now();
      feedbackMessage = 'เริ่มทำท่า $thaiName ได้เลยค่ะ';
      warningMessage = 'พร้อมแล้วเริ่มทำได้เลย';
    });

    await _speak('เริ่มทำท่า $thaiName ได้เลยค่ะ', force: true);
  }

  //สตาร์ทระบบกล้องเเละตรวจจับพิกัดโครงกระดูก
  Future<void> _startPoseDetection() async {
    try {
      final granted = await PoseLandmarker.checkCameraPermission();
      if (!granted) {
        await PoseLandmarker.requestCameraPermission();
      }

      PoseLandmarker.setConfig(
        delegate: 0,
        model: 1,
        minPoseDetectionConfidence: 0.5,
        minPoseTrackingConfidence: 0.5,
        minPosePresenceConfidence: 0.4,
      );

      //ระบบจะส่งข้อมูลพิกัดโครงกระดูก
      _poseSubscription = PoseLandmarker.poseLandmarkStream.listen((pose) {
        if (!mounted) return;
        final landmarks = pose.landmarks;

        bool hasValidBody = false;
        if (landmarks.length >= 33) {
          final nose = landmarks[0];
          final leftHip = landmarks[23];
          final rightHip = landmarks[24];
          if (nose.presence > 0.3 &&
              (leftHip.presence > 0.3 || rightHip.presence > 0.3)) {
            hasValidBody = true;
          }
        }

        setState(() {
          _landmarks = landmarks;
          _personDetected = hasValidBody;

          if (!_personDetected) {
            feedbackMessage = 'กรุณายืนให้อยู่ในบริเวณกล้อง';
            warningMessage = 'ไม่พบตัวผู้ป่วย';
          }
        });

        if (_exerciseReady &&
            !_isWatchingInstruction &&
            _personDetected &&
            !_exerciseCompleted &&
            !_isResting) {
          _checkExercise();
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        feedbackMessage = 'ไม่สามารถเปิดกล้องได้';
        warningMessage = e.toString();
      });
    }
  }

  // คำนวณมุมองศา สะโพก - เข่า - ข้อเท้า
  double _calculateAngle(
    PoseLandmarkPoint a,
    PoseLandmarkPoint b,
    PoseLandmarkPoint c,
  ) {
    final radians =
        math.atan2(c.y - b.y, c.x - b.x) - math.atan2(a.y - b.y, a.x - b.x);
    double angle = radians.abs() * 180 / math.pi;
    if (angle > 180) {
      angle = 360 - angle;
    }
    return angle;
  }

  //เช็กท่ายืน
  bool _isStandingPosture() {
    if (_landmarks.length < 33) return false;

    final leftHipY = _landmarks[23].y;
    final rightHipY = _landmarks[24].y;
    final leftKneeY = _landmarks[25].y;
    final rightKneeY = _landmarks[26].y;

    bool isLeftStanding = leftHipY < (leftKneeY - 0.12);
    bool isRightStanding = rightHipY < (rightKneeY - 0.12);

    double leftHipAngle = _calculateAngle(
      _landmarks[11],
      _landmarks[23],
      _landmarks[25],
    );
    double rightHipAngle = _calculateAngle(
      _landmarks[12],
      _landmarks[24],
      _landmarks[26],
    );
    double hipAngle = (leftHipAngle + rightHipAngle) / 2;

    if ((isLeftStanding || isRightStanding) && hipAngle >= 95) {
      return true;
    }
    return false;
  }

  //บันทึกความคืบหน้า
  Future<void> _sendPartialProgressToServer() async {
    final String url = '${ApiConfig.baseUrl}/api/patient/pain-assessment';
    try {
      int completedCount = currentExerciseIndex;
      if (currentRep >= targetRep) {
        completedCount = currentExerciseIndex + 1;
      }

      String currentExerciseTitle = _getThaiExerciseName(
        prescription.exerciseName,
      );

      String dynamicNote =
          'พักการฝึกชั่วคราว: ทำสำเร็จไปแล้ว $completedCount ท่า / กำลังทำท่า: $currentExerciseTitle (ทำไป $currentRep/$targetRep ครั้ง)';
      DateTime startTime = _exerciseStartTime ?? DateTime.now();
      DateTime endTime = DateTime.now();
      int currentSessionSeconds = endTime.difference(startTime).inSeconds;

      int totalSeconds = _accumulatedSeconds + currentSessionSeconds;
      //วินาทีรวม
      String twoDigits(int n) => n.toString().padLeft(2, '0');
      String hours = twoDigits(totalSeconds ~/ 3600);
      String minutes = twoDigits((totalSeconds % 3600) ~/ 60);
      String seconds = twoDigits(totalSeconds % 60);
      String timeSpentFormatted = "$hours:$minutes:$seconds";

      String formattedStart = startTime
          .toIso8601String()
          .replaceAll('T', ' ')
          .substring(0, 19);
      String formattedEnd = endTime
          .toIso8601String()
          .replaceAll('T', ' ')
          .substring(0, 19);

      //บันทึกความคืบหน้า
      await http.post(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'patientId': widget.patientId,
          'feeling': '',
          'note': dynamicNote,
          'completedReps': currentRep,
          'completedSets': completedSets,
          'programExerciseId': prescription.exerciseId.toString(),
          'isCompleted': false,
          'start': formattedStart,
          'end': formattedEnd,
          'timeSpent': timeSpentFormatted,
        }),
      );

      _accumulatedSeconds = totalSeconds;
      _exerciseStartTime = DateTime.now();
    } catch (e) {
      debugPrint('ส่งข้อมูลความคืบหน้าบางส่วนไม่สำเร็จ: $e');
    }
  }

  //สรุปภาพรวมปฏทิน
  Future<void> _updateProgressToServer(int count, bool isCompleted) async {
    final String progressUrl =
        '${ApiConfig.baseUrl}/api/patient/progress/${widget.patientId}';
    try {
      await http.post(
        Uri.parse(progressUrl),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'completedCount': count,
          'isTodayCompleted': isCompleted,
        }),
      );
      debugPrint('✅ อัปเดตความคืบหน้าขึ้น Server สำเร็จ');
    } catch (e) {
      debugPrint('❌ อัปเดตความคืบหน้าไม่สำเร็จ: $e');
    }
  }

  //วิ่งเข้ามาเช็กที่ฟังก์ชัน
  void _checkExercise() {
    if (!_personDetected ||
        _isResting ||
        _exerciseCompleted ||
        currentRep >= targetRep ||
        _isWatchingInstruction ||
        !_exerciseReady) {
      return;
    }

    String exerciseName = prescription.exerciseName.toLowerCase();
    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    // ท่าเดิน (กลุ่ม Balance Step / Gait / Walking)
    // GROUP 1: BALANCE_STEP — heel_toe_walking / gait_toe_walk / calf_raises

    if (_isWalkingOrGaitExercise()) {
      if (_landmarks.length < 33) return;

      final leftShoulder = _landmarks[11];
      final rightShoulder = _landmarks[12];
      final leftAnkle = _landmarks[27];
      final rightAnkle = _landmarks[28];
      final nose = _landmarks[0];

      if (nose.presence < 0.4 ||
          leftAnkle.presence < 0.4 ||
          rightAnkle.presence < 0.4) {
        setState(() {
          warningMessage = 'กรุณายืนหันข้างให้เห็นตัวชัดเจน';
        });
        return;
      }

      double shoulderMidX = (leftShoulder.x + rightShoulder.x) / 2;
      double noseOffset = (nose.x - shoulderMidX).abs();
      double shoulderDistX = (leftShoulder.x - rightShoulder.x).abs();

      bool isFacingFront = (noseOffset < 0.03 || shoulderDistX > 0.14);

      // เมื่อครบ 5 ก้าวแล้ว ต้องเข้าสู่โหมดรอหมุนตัว
      if (currentRep >= 5 && _isWaitingForTurnAround) {
        // หากผู้ป่วยยังหันหน้าเข้ากล้องอยู่ (กำลังหมุนตัว) ห้ามนับ
        if (isFacingFront) {
          _hasResumedWalkingAfterTurn = false;
          setState(() {
            feedbackMessage = 'กรุณาหมุนตัวแล้วเริ่มทำต่อ';
            warningMessage =
                '🔄 กำลังหมุนตัว... (กรุณาหันข้างให้เรียบร้อยก่อน)';
          });
          _speak('กรุณาหมุนตัวแล้วเริ่มทำต่อค่ะ', force: false);
          _lastAnkleX = null;
          return;
        } else {
          // หมุนตัวหันข้างสำเร็จแล้ว (isFacingFront เป็น false)
          double ankleDeltaX = (leftAnkle.x - rightAnkle.x).abs();

          // รอให้มีการขยับก้าวขาจริงๆ หลังจากหมุนตัวเสร็จ
          if (!_hasResumedWalkingAfterTurn && ankleDeltaX > 0.04) {
            _hasResumedWalkingAfterTurn = true;
          }

          // เมื่อหมุนตัวเสร็จและเริ่มก้าวขาทำท่าเดินจริงๆ แล้ว ค่อยนับเป็นครั้งที่ 6
          if (_hasResumedWalkingAfterTurn && ankleDeltaX > 0.05) {
            _isWaitingForTurnAround = false;
            _hasResumedWalkingAfterTurn = false;
            _lastAnkleX = (leftAnkle.presence > rightAnkle.presence)
                ? leftAnkle.x
                : rightAnkle.x;

            _countWalkingStepRep();
            _speak('หมุนตัวแล้ว เริ่มนับเป็นครั้งที่ 6 ค่ะ', force: true);
            return;
          }

          setState(() {
            feedbackMessage = 'กรุณาหมุนตัวแล้วเริ่มทำต่อ';
            warningMessage =
                '🔄 หมุนตัวแล้ว! ก้าวขาเดินต่อเพื่อเริ่มนับครั้งที่ 6';
          });
          return;
        }
      }

      if (isFacingFront) {
        setState(() {
          warningMessage = 'กำลังหมุนตัว (ห้ามหันหน้าเข้ากล้อง)';
        });
        _lastAnkleX = null;
        return;
      }

      double currentAnkleX = (leftAnkle.presence > rightAnkle.presence)
          ? leftAnkle.x
          : rightAnkle.x;
      final now = DateTime.now();
      bool isCooldownPassed =
          _lastStepTime == null ||
          now.difference(_lastStepTime!).inMilliseconds >= 1200;

      if (_lastAnkleX == null) {
        _lastAnkleX = currentAnkleX;
        return;
      }

      double stepDistance = (currentAnkleX - _lastAnkleX!).abs();
      bool isLegsSwapped = (leftAnkle.x - rightAnkle.x).abs() > 0.06;

      if (!_hasStartedWalking) {
        if (stepDistance > 0.04 && isLegsSwapped && isCooldownPassed) {
          _hasStartedWalking = true;
          _lastStepTime = now;
          _lastAnkleX = currentAnkleX;
          _countWalkingStepRep();
        } else {
          setState(() {
            feedbackMessage = 'กำลังทำท่า: $thaiName';
            warningMessage = 'กรุณาก้าวเดินสลับเท้าให้ถูกต้องเพื่อเริ่มนับ';
          });
        }
        return;
      }

      if (stepDistance > 0.035 && isLegsSwapped && isCooldownPassed) {
        _lastStepTime = now;
        _lastAnkleX = currentAnkleX;
        _countWalkingStepRep();
        return;
      }

      if (stepDistance < 0.01) {
        _lastAnkleX = _lastAnkleX! * 0.85 + currentAnkleX * 0.15;
      }

      setState(() {
        feedbackMessage = 'กำลังทำท่า: $thaiName';
        warningMessage = 'กำลังเดินสลับขา...';
      });
      return;
    }

    bool isCalfRaise = _isCalfRaiseExercise();
    bool isToeRaise = _isToeRaiseExercise();
    // GROUP 5: SQUAT_SIT — ระบุท่าจริงจาก Exercise_Name
    bool isSitToStand =
        exerciseName.contains('sit_to_stand') ||
        exerciseName.contains('ลุกยืน');
    bool isSquat = _isSquatExercise();
    bool isSeatedKneeExtension =
        exerciseName.contains('seated') ||
        exerciseName.contains('knee_extensions') ||
        exerciseName.contains('เหยียดเข่า');

    bool isStepTouch =
        exerciseName.contains('step') ||
        exerciseName.contains('touch') ||
        exerciseName.contains('ก้าว') ||
        exerciseName.contains('ชิด');

    bool isSideLeg =
        (exerciseName.contains('side') ||
            exerciseName.contains('กางขา') ||
            exerciseName.contains('ด้านข้าง')) &&
        !isStepTouch;

    // GROUP 2: CALF_RAISE — heel_raise
    if (isCalfRaise) {
      if (!_isProperDistanceForCalfOrToe()) {
        setState(() {
          feedbackMessage =
              'กรุณาถอยหลังให้เห็นตัวเต็มตัว และ "หันด้านข้าง" ให้กล้อง';
          warningMessage = '⚠️ ต้องยืนหันข้างและถอยหลังให้เห็นข้อเท้าชัดเจน';
        });
        _stableFrameCount = 0;
        _baselineAnkleY = null;
        return;
      }

      if (_stableFrameCount < 10) {
        _stableFrameCount++;
        _baselineAnkleY = null;
        setState(() {
          feedbackMessage = 'ยืนหันข้างนิ่งๆ เตรียมตัวทำท่าเขย่งปลายเท้า';
          warningMessage = 'กำลังเตรียมระบบตรวจจับ...';
        });
        return;
      }

      if (_baselineAnkleY == null) {
        final leftAnkle = _landmarks[27];
        final rightAnkle = _landmarks[28];
        _baselineAnkleY = (leftAnkle.y + rightAnkle.y) / 2;
      }

      bool isUp = _isHeelRaisedUp();
      bool isDown = _isHeelDown();

      if (!_hasHeelRaised) {
        if (isUp) {
          _hasHeelRaised = true;
          setState(() {
            feedbackMessage =
                'ยกส้นเท้าขึ้นแล้ว! กรุณาวางส้นลงราบเพื่อนับ 1 ครั้ง';
            warningMessage = 'เยี่ยม! ค่อยๆ วางส้นลง';
          });
          _speak('ยกขึ้นแล้ว วางส้นลงค่ะ', force: false);
        } else {
          setState(() {
            feedbackMessage = 'กำลังทำท่า: เขย่งปลายเท้า';
            warningMessage = 'ยืนหันข้าง | เขย่งปลายเท้าขึ้นให้สุด';
          });
        }
        return;
      }

      if (_hasHeelRaised) {
        if (isDown) {
          _hasHeelRaised = false;
          _baselineAnkleY = null;
          _completeOneRepHeelRaise();
        } else {
          setState(() {
            feedbackMessage = 'กำลังทำท่า: ค้างไว้ - กรุณาวางส้นเท้าลงราบ';
            warningMessage = 'วางส้นเท้าลงเพื่อบันทึกผล';
          });
        }
        return;
      }
      return;
    }

    // GROUP 2: CALF_RAISE — toe_raise
    if (isToeRaise) {
      if (!_isProperDistanceForCalfOrToe()) {
        setState(() {
          feedbackMessage =
              'กรุณาถอยหลังให้เห็นตัวเต็มตัว และ "หันด้านข้าง" ให้กล้อง';
          warningMessage = '⚠️ ต้องยืนหันข้างและถอยหลังให้เห็นปลายเท้าชัดเจน';
        });
        _stableFrameCount = 0;
        _baselineToeY = null;
        return;
      }

      if (_stableFrameCount < 10) {
        _stableFrameCount++;
        _baselineToeY = null;
        setState(() {
          feedbackMessage = 'ยืนหันข้างนิ่งๆ เตรียมตัวทำท่าเขย่งส้นเท้า';
          warningMessage = 'กำลังเตรียมระบบตรวจจับ...';
        });
        return;
      }

      if (_baselineToeY == null) {
        final leftToe = _landmarks[31];
        final rightToe = _landmarks[32];
        _baselineToeY = (leftToe.y + rightToe.y) / 2;
      }

      bool isUp = _isToeRaisedUp();
      bool isDown = _isToeDown();

      if (!_hasToeRaised) {
        if (isUp) {
          _hasToeRaised = true;
          setState(() {
            feedbackMessage =
                'กระดกปลายเท้าขึ้นแล้ว! กรุณาวางเท้าลงราบเพื่อนับ 1 ครั้ง';
            warningMessage = 'เยี่ยม! ค่อยๆ วางเท้าลง';
          });
          _speak('กระดกปลายเท้าขึ้นแล้ว วางเท้าลงค่ะ', force: false);
        } else {
          setState(() {
            feedbackMessage = 'กำลังทำท่า: เขย่งส้นเท้า';
            warningMessage = 'ยืนหันข้าง | กระดกปลายเท้าขึ้นและลง';
          });
        }
        return;
      }

      if (_hasToeRaised) {
        if (isDown) {
          _hasToeRaised = false;
          _baselineToeY = null;
          _completeOneRepToeRaise();
        } else {
          setState(() {
            feedbackMessage = 'กำลังทำท่า: ค้างไว้ - กรุณาวางปลายเท้าลงราบ';
            warningMessage = 'วางปลายเท้าลงเพื่อบันทึกผล';
          });
        }
        return;
      }
      return;
    }

    // GROUP 5: SQUAT_SIT — sit_to_stand
    if (isSitToStand && !isSquat) {
      bool standing = _isStandingUp();
      bool sitting = _isSittingOnChair();

      if (!_hasStoodUpForSitToStand) {
        if (standing) {
          _hasStoodUpForSitToStand = true;
          setState(() {
            feedbackMessage = 'ลุกยืนขึ้นแล้ว! ตอนนี้ให้นั่งลงเพื่อนับ 1 ครั้ง';
            warningMessage = 'เยี่ยม! ค่อยๆ นั่งลงบนเก้าอี้';
          });
          _speak('ลุกขึ้นแล้ว นั่งลงได้เลยค่ะ', force: false);
        } else {
          setState(() {
            feedbackMessage = 'กำลังทำท่า: ท่าลุกยืนและนั่งลงบนเก้าอี้';
            warningMessage = 'ค่อยๆ ลุกขึ้นยืนตรง';
          });
        }
        return;
      }

      if (_hasStoodUpForSitToStand) {
        if (sitting) {
          _hasStoodUpForSitToStand = false;
          _completeOneRepSitToStand();
        } else {
          setState(() {
            feedbackMessage = 'กำลังทำท่า: ลุกยืนและนั่งลง';
            warningMessage = 'นั่งลงบนเก้าอี้เพื่อนับ 1 ครั้ง';
          });
        }
        return;
      }
      return;
    }

    // GROUP 5: SQUAT_SIT — squat
    if (isSquat) {
      bool sitting = _isSittingOnChair();
      bool standing = _isStandingUp();

      if (!_hasSquatted) {
        if (sitting) {
          _hasSquatted = true;
          setState(() {
            feedbackMessage = 'ย่อตัวลงแล้ว! แล้วยืนขึ้นตรงๆ';
            warningMessage = 'เยี่ยม! ค่อยๆ ยืนขึ้นตรง';
          });
          _speak('ย่อลงแล้ว ยืนขึ้นได้เลยครับ', force: false);
        } else {
          setState(() {
            feedbackMessage = 'กำลังทำท่า: ท่าสควอท';
            warningMessage = 'ค่อยๆ ย่อตัวลง';
          });
        }
        return;
      }

      if (_hasSquatted) {
        if (standing) {
          _hasSquatted = false;
          _completeOneRepForSquat();
        } else {
          setState(() {
            feedbackMessage = 'กำลังทำท่า: ท่าสควอท';
            warningMessage = 'ยืนขึ้นนับ 1 ครั้ง';
          });
        }
        return;
      }
      return;
    }

    double leftAngle = _getLeftKneeAngle();
    double rightAngle = _getRightKneeAngle();

    bool wrongSideDetected = false;
    // GROUP 3: KNEE_BEND — seated_knee_extensions
    if (isSeatedKneeExtension) {
      // ตรรกะท่านั่งเหยียดเข่า
      // 1) ต้องตรวจพบว่านั่งอยู่ก่อน
      // 2) ต้องงอเข่าข้างที่ถึงคิวกลับสู่ท่าเริ่มต้นก่อน
      // 3) จากนั้นจึงเหยียดเข่าข้างเดิมและเริ่มจับเวลาค้างท่า

      if (!isSeatedPosture()) {
        _seatedKneeReadyForExtension = false;
        _stopHoldTimer();
        setState(() {
          feedbackMessage = 'กรุณานั่งลงบนเก้าอี้ก่อนเริ่มทำท่า';
          warningMessage = '⚠️ ต้องนั่งให้เรียบร้อยก่อน ระบบจึงจะเริ่มนับ';
        });
        _speak('กรุณานั่งลงบนเก้าอี้ก่อนเริ่มทำท่าค่ะ', force: false);
        return;
      }
      //ดูว่าคิวข้างไหน
      final double activeKneeAngle = currentLeg == 'ซ้าย'
          ? leftAngle
          : rightAngle;
      final double inactiveKneeAngle = currentLeg == 'ซ้าย'
          ? rightAngle
          : leftAngle;

      // ตรวจจับการเหยียดผิดข้าง โดยไม่ให้การเหยียดข้างที่ยังไม่ถึงคิวเริ่มนับ
      wrongSideDetected =
          inactiveKneeAngle >= _seatedKneeExtendedAngle &&
          activeKneeAngle < _seatedKneeStartAngle;

      // ยังไม่อนุญาตให้นับ จนกว่าผู้ป่วยจะงอเข่าข้างที่ถึงคิวก่อน
      if (!_seatedKneeReadyForExtension) {
        _stopHoldTimer();
        if (activeKneeAngle <= _seatedKneeStartAngle) {
          _seatedKneeReadyForExtension = true;
          setState(() {
            feedbackMessage = 'ท่าเริ่มต้นถูกต้องแล้ว';
            warningMessage = 'ค่อยๆ เหยียดเข่าขา$currentLeg ไปด้านหน้า';
          });
        } else {
          setState(() {
            feedbackMessage = 'กรุณางอเข่าขา$currentLeg กลับก่อน';
            warningMessage =
                'นั่งให้มั่นคง แล้วงอเข่าขา$currentLeg เพื่อเตรียมเริ่มนับ';
          });
        }
        return;
      }
    } else {
      // ที่ต้องยืนงอเข่าไปด้านหลัง ,ด้านหน้า
      if (!_isStandingPosture()) {
        setState(() {
          feedbackMessage = 'ทำผิดท่า! ต้องยืนขึ้นเพื่อทำท่านี้';
          warningMessage = 'ทำผิดท่า: ต้องยืนเท่านั้น';
        });
        _stopHoldTimer();
        return;
      }
      //เช็กว่าทำผิดข้างไหม
      wrongSideDetected = currentLeg == 'ซ้าย'
          ? (isSideLeg
                ? (_isRightLegAbducted() && !_isLeftLegAbducted())
                : (_isRightKneeFlexed() && !_isLeftKneeFlexed()))
          : (isSideLeg
                ? (_isLeftLegAbducted() && !_isRightLegAbducted())
                : (_isLeftKneeFlexed() && !_isRightKneeFlexed()));
    }

    if (wrongSideDetected) {
      _wrongSideFrames++;
      _stopHoldTimer();

      if (_wrongSideFrames >= _wrongSideThreshold) {
        final String requiredLeg = currentLeg;
        if (!_wrongSideAlerted) {
          _wrongSideAlerted = true;
          _speak(
            requiredLeg == 'ซ้าย'
                ? 'ทำผิดข้างค่ะ ตอนนี้ต้องทำขาซ้าย'
                : 'ทำผิดข้างค่ะ ตอนนี้ต้องทำขาขวา',
            force: true,
          );
        }

        setState(() {
          feedbackMessage = 'ทำผิดขา! ตอนนี้ต้องทำขา$requiredLeg เท่านั้น';
          warningMessage = '⚠️ แจ้งเตือน: ทำผิดข้าง (กรุณาทำขา $requiredLeg)';
        });
      }
      return;
    } else {
      _wrongSideFrames = 0;
      _wrongSideAlerted = false;
    }

    // GROUP 4: LEG_RAISE — step_touch
    if (isStepTouch) {
      bool isOut = currentLeg == 'ซ้าย'
          ? _isLeftStepTouch()
          : _isRightStepTouch();
      final leftAnkle = _landmarks[27];
      final rightAnkle = _landmarks[28];
      final leftHip = _landmarks[23];
      final rightHip = _landmarks[24];
      double hipWidth = (leftHip.x - rightHip.x).abs();
      if (hipWidth == 0) hipWidth = 0.1;
      double ankleDistance = (leftAnkle.x - rightAnkle.x).abs();
      bool isTogether = ankleDistance < (hipWidth * 1.15);

      if (isOut && !_hasSteppedOut) {
        setState(() {
          _hasSteppedOut = true;
          feedbackMessage = 'ก้าวขา $currentLeg ออกแล้ว! ดึงกลับมาชิดค่ะ';
          warningMessage = 'ดึงเท้า $currentLeg กลับมาชิดกัน';
        });
      } else if (_hasSteppedOut && isTogether) {
        _hasSteppedOut = false;
        _completeOneRepStepTouch();
      } else if (!_hasSteppedOut) {
        setState(() {
          feedbackMessage = 'กำลังทำท่า: $thaiName (ขา$currentLeg)';
          warningMessage = 'ค่อยๆ ก้าวขา $currentLeg ออกด้านข้าง';
        });
      }
      return;
    }

    if (!isSeatedKneeExtension) {
      bool isAtStartPose = false;

      // GROUP 4: LEG_RAISE — side_leg_raise
      if (isSideLeg) {
        final hip = currentLeg == 'ซ้าย' ? _landmarks[23] : _landmarks[24];
        final ankle = currentLeg == 'ซ้าย' ? _landmarks[27] : _landmarks[28];
        final leftHip = _landmarks[23];
        final rightHip = _landmarks[24];
        double hipWidth = (leftHip.x - rightHip.x).abs();
        if (hipWidth < 0.001) hipWidth = 0.1;

        double kneeAngle = currentLeg == 'ซ้าย' ? leftAngle : rightAngle;
        bool kneeIsStraight = kneeAngle >= 150;
        bool legIsNeutral = (ankle.x - hip.x).abs() <= hipWidth * 1.0;
        isAtStartPose = kneeIsStraight && legIsNeutral;
      } else {
        double currentKneeAngle = currentLeg == 'ซ้าย' ? leftAngle : rightAngle;
        isAtStartPose = currentKneeAngle >= 160;
      }

      if (!_hasReturnedToStart) {
        if (isAtStartPose) {
          _hasReturnedToStart = true;
          setState(() {
            feedbackMessage = 'อยู่ในท่าเริ่มต้นถูกต้องแล้ว';
            warningMessage = 'เริ่มยก/งอขา $currentLeg ได้เลย';
          });
        } else {
          _stopHoldTimer();
          setState(() {
            feedbackMessage = 'กรุณากลับสู่ท่าเริ่มต้นก่อน';
            warningMessage = isSideLeg
                ? 'ยืนตรง วางขาให้ชิดตำแหน่งปกติก่อนยกออกด้านข้าง'
                : 'ยืนตัวตรง เหยียดเข่าให้ตรงก่อนเริ่มยกขา';
          });
        }
        return;
      }
    }
    //
    bool isCorrectPose = false;
    if (isSeatedKneeExtension) {
      // จะเริ่มจับเวลาหลังจากผ่านท่าเริ่มต้น (งอเข่า) แล้วเท่านั้น
      final double activeKneeAngle = currentLeg == 'ซ้าย'
          ? leftAngle
          : rightAngle;
      isCorrectPose =
          _seatedKneeReadyForExtension &&
          activeKneeAngle >= _seatedKneeExtendedAngle;
    } else if (isSideLeg) {
      isCorrectPose = currentLeg == 'ซ้าย'
          ? _isLeftLegAbducted()
          : _isRightLegAbducted();
    } else {
      isCorrectPose = currentLeg == 'ซ้าย'
          ? _isLeftKneeFlexed()
          : _isRightKneeFlexed();
    }

    // จะเริ่มนับรอบก็ต่อเมื่อผู้ป่วยทำท่าทางถูกต้องแล้วเท่านั้น
    if (isCorrectPose) {
      _startHoldTimer();
    } else {
      if (_isHoldingCorrectPose) {
        _stopHoldTimer();
      }
      bool isFrontKnee =
          thaiName.contains('ด้านหน้า') ||
          prescription.exerciseName.toLowerCase().contains('standing') ||
          prescription.exerciseName.toLowerCase().contains('knee');
      setState(() {
        feedbackMessage = 'กำลังทำท่า: $thaiName (ขา$currentLeg)';
        warningMessage = isSeatedKneeExtension
            ? 'ค่อยๆ เหยียดขา $currentLeg ไปด้านหน้า'
            : (isSideLeg
                  ? 'ค่อยๆ ยืด/ยกขา $currentLeg ไปด้านข้าง'
                  : (isFrontKnee
                        ? 'ค่อยๆ ยกเข่าขา $currentLeg ขึ้นด้านหน้า'
                        : 'ค่อยๆ งอเข่าขา $currentLeg ไปด้านหลัง'));
      });
    }
  }

  //เรียกใช้นับก้าว
  void _countWalkingStepRep() {
    if (!mounted ||
        _exerciseCompleted ||
        _isResting ||
        _isWaitingForTurnAround ||
        !_exerciseReady ||
        _isWatchingInstruction) {
      return;
    }

    currentRep++;
    _speak('$currentRep', force: true);

    if (currentRep == 5) {
      _isWaitingForTurnAround = true;
      _hasResumedWalkingAfterTurn = false;
      _speak('กรุณาหมุนตัวแล้วเริ่มทำต่อค่ะ', force: true);
    }

    if (targetRep > 0 && currentRep >= targetRep) {
      Future.delayed(const Duration(milliseconds: 1800), () {
        if (mounted) {
          _completeSet();
        }
      });
    } else {
      setState(() {
        feedbackMessage = 'ก้าวต่อไป ($currentRep/$targetRep ก้าว)';
        warningMessage = (currentRep == 5)
            ? '🔄 กรุณาหมุนตัวแล้วเริ่มทำต่อ'
            : '';
      });
    }
  }

  //ยกส้นเท้า
  bool _isHeelRaisedUp() {
    if (_landmarks.length < 33) return false;
    final leftAnkle = _landmarks[27];
    final rightAnkle = _landmarks[28];
    if (leftAnkle.presence < 0.4 && rightAnkle.presence < 0.4) return false;
    double ankleY = (leftAnkle.y + rightAnkle.y) / 2;
    if (_baselineAnkleY == null) {
      _baselineAnkleY = ankleY;
      return false;
    }
    return (_baselineAnkleY! - ankleY) > 0.012;
  }

  bool _isHeelDown() {
    if (_landmarks.length < 33) return false;
    final leftAnkle = _landmarks[27];
    final rightAnkle = _landmarks[28];
    if (_baselineAnkleY == null) return true;
    double currentAnkleY = (leftAnkle.y + rightAnkle.y) / 2;
    return (currentAnkleY - _baselineAnkleY!).abs() < 0.004;
  }

  //ยกปลายเท้า
  bool _isToeRaisedUp() {
    if (_landmarks.length < 33) return false;
    final leftToe = _landmarks[31];
    final rightToe = _landmarks[32];
    if (leftToe.presence < 0.4 && rightToe.presence < 0.4) return false;
    double toeY = (leftToe.y + rightToe.y) / 2;
    if (_baselineToeY == null) {
      _baselineToeY = toeY;
      return false;
    }
    return (_baselineToeY! - toeY) > 0.012;
  }

  bool _isToeDown() {
    if (_landmarks.length < 33) return false;
    final leftToe = _landmarks[31];
    final rightToe = _landmarks[32];
    if (_baselineToeY == null) return true;
    double currentToeY = (leftToe.y + rightToe.y) / 2;
    return (currentToeY - _baselineToeY!).abs() < 0.004;
  }

  void _startHoldTimer() {
    if (_isHoldingCorrectPose ||
        currentRep >= targetRep ||
        _isResting ||
        _exerciseCompleted ||
        !_exerciseReady ||
        _isWatchingInstruction) {
      return;
    }

    _isHoldingCorrectPose = true;
    _holdSeconds = 0;
    _holdTimer?.cancel();

    _holdTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted ||
          currentRep >= targetRep ||
          _isResting ||
          _exerciseCompleted) {
        timer.cancel();
        _holdTimer = null;
        return;
      }

      _holdSeconds++;
      if (_holdSeconds <= holdTargetSeconds) {
        _speak('$_holdSeconds', force: true);
      }

      String thaiName = _getThaiExerciseName(prescription.exerciseName);
      setState(() {
        feedbackMessage =
            'กำลังทำท่า: $thaiName (ขา$currentLeg)\nท่าถูกต้อง ค้างไว้ $_holdSeconds / $holdTargetSeconds วินาที';
        warningMessage = 'กำลังค้างท่าทาง...';
      });

      if (_holdSeconds >= holdTargetSeconds) {
        timer.cancel();
        _holdTimer = null;
        Future.delayed(const Duration(milliseconds: 500), () {
          if (!mounted) return;
          _isHoldingCorrectPose = false;
          _completeOneRep();
        });
      }
    });
  }

  void _stopHoldTimer() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _isHoldingCorrectPose = false;
    _holdSeconds = 0;
  }

  //ท่าก้าวชิด
  void _completeOneRepStepTouch() {
    if (!mounted ||
        _exerciseCompleted ||
        _isResting ||
        currentRep >= targetRep) {
      return;
    }
    currentRep++;

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    if (currentRep < targetRep) {
      currentLeg = currentLeg == 'ซ้าย' ? 'ขวา' : 'ซ้าย';
      _speak(
        '$currentRep ครั้ง เยี่ยมมาก! เปลี่ยนมาทำขา $currentLeg',
        force: true,
      );
      setState(() {
        feedbackMessage = 'เก่งมาก! ทำครบแล้ว สลับมาทำขา$currentLeg';
        warningMessage = 'เตรียมก้าวขา $currentLeg';
      });
      return;
    }

    currentRep = targetRep;
    _speak('ครบเป้าหมายเซตนี้แล้วค่ะ', force: true);
    setState(() {
      feedbackMessage = 'เยี่ยมมาก จบเซตท่า $thaiName แล้วค่ะ';
      warningMessage = 'พักผ่อนสักครู่รอทำเซตถัดไป';
    });
    _completeSet();
  }

  //ยกส้นเท้า
  void _completeOneRepHeelRaise() async {
    if (!mounted ||
        _exerciseCompleted ||
        _isResting ||
        currentRep >= targetRep) {
      return;
    }
    currentRep++;
    _hasHeelRaised = false;
    _baselineAnkleY = null;

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    if (currentRep < targetRep) {
      await _speak('$currentRep ครั้ง เยี่ยมมากค่ะ', force: true);
      setState(() {
        feedbackMessage = 'เก่งมาก! ทำครบไป $currentRep ครั้งแล้ว';
        warningMessage = 'เตรียมเขย่งปลายเท้าครั้งถัดไป';
      });
      return;
    }

    currentRep = targetRep;
    await _speak('ครบเป้าหมายเซตนี้แล้วค่ะ', force: true);
    setState(() {
      feedbackMessage = 'เยี่ยมมาก จบเซตท่า $thaiName แล้วค่ะ';
      warningMessage = 'พักผ่อนสักครู่รอทำเซตถัดไป';
    });
    _completeSet();
  }

  //เขย่งปลายเท้า
  void _completeOneRepToeRaise() async {
    if (!mounted ||
        _exerciseCompleted ||
        _isResting ||
        currentRep >= targetRep) {
      return;
    }
    currentRep++;
    _hasToeRaised = false;
    _baselineToeY = null;

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    if (currentRep < targetRep) {
      await _speak('$currentRep ครั้ง เยี่ยมมากค่ะ', force: true);
      setState(() {
        feedbackMessage = 'เก่งมาก! ทำครบไป $currentRep ครั้งแล้ว';
        warningMessage = 'เตรียมกระดกปลายเท้าครั้งถัดไป';
      });
      return;
    }

    currentRep = targetRep;
    await _speak('ครบเป้าหมายเซตนี้แล้วค่ะ', force: true);
    setState(() {
      feedbackMessage = 'เยี่ยมมาก จบเซตท่า $thaiName แล้วค่ะ';
      warningMessage = 'พักผ่อนสักครู่รอทำเซตถัดไป';
    });
    _completeSet();
  }

  //ท่าลุกนั่ง
  void _completeOneRepSitToStand() {
    if (!mounted ||
        _exerciseCompleted ||
        _isResting ||
        currentRep >= targetRep) {
      return;
    }
    currentRep++;
    _hasStoodUpForSitToStand = false;

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    if (currentRep < targetRep) {
      _speak(
        '$currentRep ครั้ง เยี่ยมมาก ลุกขึ้นยืนแล้วนั่งลงใหม่ค่ะ',
        force: true,
      );
      setState(() {
        feedbackMessage = 'เก่งมาก! ทำครบไป $currentRep ครั้งแล้ว';
        warningMessage = 'เตรียมตัวลุกขึ้นยืนครั้งถัดไป';
      });
      return;
    }

    currentRep = targetRep;
    _speak('ครบเป้าหมายเซตนี้แล้วค่ะ', force: true);
    setState(() {
      feedbackMessage = 'เยี่ยมมาก จบเซตท่า $thaiName แล้วค่ะ';
      warningMessage = 'พักผ่อนสักครู่รอทำเซตถัดไป';
    });
    _completeSet();
  }

  void _completeOneRepForSquat() {
    if (!mounted ||
        _exerciseCompleted ||
        _isResting ||
        currentRep >= targetRep) {
      return;
    }
    currentRep++;
    _hasSquatted = false;

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    if (currentRep < targetRep) {
      _speak('$currentRep ครั้ง เยี่ยมมาก ย่อครั้งถัดไปเลยค่ะ', force: true);
      setState(() {
        feedbackMessage = 'เก่งมาก! ทำได้ $currentRep ครั้งแล้ว';
        warningMessage = 'เตรียมตัวย่อลงครั้งถัดไป';
      });
      return;
    }

    currentRep = targetRep;
    _speak('ครบเป้าหมายเซตนี้แล้วค่ะ', force: true);
    setState(() {
      feedbackMessage = 'เยี่ยมมาก จบเซตท่า $thaiName แล้วค่ะ';
      warningMessage = 'พักผ่อนสักครู่รอทำเซตถัดไป';
    });
    _completeSet();
  }

  //บันทึกความสำเร็จหลัก
  void _completeOneRep() {
    if (!mounted ||
        _exerciseCompleted ||
        _isResting ||
        currentRep >= targetRep) {
      return;
    }
    _stopHoldTimer();
    currentRep++;
    _hasReturnedToStart = false;
    _seatedKneeReadyForExtension = false;

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    if (currentRep < targetRep) {
      currentLeg = currentLeg == 'ซ้าย' ? 'ขวา' : 'ซ้าย';
      String legName = currentLeg;

      _isResting = true;
      Future.delayed(const Duration(milliseconds: 1500), () {
        if (!mounted) return;
        setState(() {
          _isResting = false;
          _wrongSideFrames = 0;
          _wrongSideAlerted = false;
          feedbackMessage = 'สลับมาทำขา$legNameแล้ว';
          warningMessage = 'เตรียมพร้อมทำท่า $thaiName ต่อ';
        });
        _speak('สลับมาทำขา $legName ในท่า $thaiName ต่อค่ะ', force: true);
      });
      return;
    }

    currentRep = targetRep;
    _speak('ครบเป้าหมายเซตนี้แล้วค่ะ', force: true);
    setState(() {
      feedbackMessage = 'เยี่ยมมาก จบเซตท่า $thaiName แล้วค่ะ';
      warningMessage = 'พักผ่อนสักครู่รอทำเซตถัดไป';
    });
    _completeSet();
  }

  //ผู้ป่วยทำครบรอบเซสชัน
  Future<void> _completeSet() async {
    _stopHoldTimer();
    completedSets++;

    await _sendPartialProgressToServer();

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    if (completedSets >= targetSet) {
      if (currentExerciseIndex < widget.prescriptions.length - 1) {
        if (widget.onExerciseFinished != null) {
          widget.onExerciseFinished!(currentExerciseIndex + 1);
        }
        await _speak(
          'ยอดเยี่ยมมากค่ะ ทำท่า $thaiName ครบเซตแล้วค่ะ กำลังเปลี่ยนไปท่าถัดไป',
          force: true,
        );
        await Future.delayed(const Duration(seconds: 2));
        if (!mounted) return;
        setState(() {
          currentExerciseIndex++;
          completedSets = 0;
          currentRep = 0;
          currentLeg = 'ซ้าย';
          _seatedKneeReadyForExtension = false;
          _wrongSideFrames = 0;
          _wrongSideAlerted = false;
          _hasSteppedOut = false;
          _hasReturnedToStart = false;
          _hasSquatted = false;
          _hasHeelRaised = false;
          _hasToeRaised = false;
          _baselineToeY = null;
          _stableFrameCount = 0;
          _hasStartedWalking = false;
          _isWaitingForTurnAround = false;
          _hasResumedWalkingAfterTurn = false;
          _accumulatedSeconds = 0;
          _exerciseStartTime = DateTime.now();
        });
        await _initializeVideo();
        return;
      }
      //ส่งข้อมูลสรุปผลความสำเร็จทั้งหมด
      await _updateProgressToServer(widget.prescriptions.length, true);

      if (widget.onExerciseFinished != null) {
        widget.onExerciseFinished!(widget.prescriptions.length);
      }

      setState(() {
        _exerciseCompleted = true;
        _isResting = true;
        feedbackMessage = 'ออกกำลังกายครบทุกท่าของวันนี้แล้ว!';
        warningMessage = 'ทำครบทุกท่าแล้ว 🎉';
      });

      await _speak(
        'ยอดเยี่ยมมากค่ะ วันนี้ออกกำลังกายครบทุกท่าแล้วค่ะ',
        force: true,
      );
      await Future.delayed(const Duration(seconds: 4));
      if (!mounted) return;

      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (context) => Chat(
            patientId: widget.patientId,
            patientName: widget.patientName,
            completedReps: targetRep,
            completedSets: targetSet,
            programExerciseId: prescription.exerciseId.toString(),
          ),
        ),
      );
      return;
    }

    setState(() {
      _isResting = true;
      feedbackMessage = 'พักผ่อนสักครู่รอทำเซตถัดไป';
      warningMessage = 'พักผ่อนสักครู่รอทำเซตถัดไป';
    });

    await _speak('พักผ่อนสักครู่รอทำเซตถัดไป', force: true);

    Future.delayed(const Duration(seconds: 10), () {
      if (!mounted) return;
      setState(() {
        _isResting = false;
        currentRep = 0;
        currentLeg = 'ซ้าย';
        _seatedKneeReadyForExtension = false;
        _wrongSideFrames = 0;
        _wrongSideAlerted = false;
        _holdSeconds = 0;
        _isHoldingCorrectPose = false;
        _hasSteppedOut = false;
        _hasReturnedToStart = false;
        _hasHeelRaised = false;
        _stableFrameCount = 0;
        _hasStartedWalking = false;
        _isWaitingForTurnAround = false;
        feedbackMessage = 'พักผ่อนครบแล้วเริ่มทำท่า $thaiName';
        warningMessage = 'พักผ่อนครบแล้วเริ่มทำท่า';
      });
      _speak('พักผ่อนครบแล้วเริ่มทำท่า $thaiName', force: true);
    });
  }
void _showPauseConfirmationDialog() {
  _stopHoldTimer();
  final screenContext = context; // เก็บ context ของหน้า ExerciseScreen ไว้ชัดเจน

  showDialog(
    context: screenContext,
    barrierDismissible: false,
    builder: (BuildContext dialogContext) {
      bool isSubmitting = false;

      return StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            backgroundColor: const Color(0xFFC7F3FD),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'ต้องการพักการฝึกชั่วคราวใช่ไหม?',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF1B4954),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'ระบบจะบันทึกความคืบหน้า\nของท่าที่คุณทำไปแล้วไว้\nคุณสามารถกลับมาทำต่อได้\nจนถึงเที่ยงคืนของวันนี้',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    color: Colors.black87,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          backgroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        onPressed: isSubmitting
                            ? null
                            : () => Navigator.of(dialogContext).pop(),
                        child: const Text(
                          'ยกเลิก',
                          style: TextStyle(
                            color: Colors.black87,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF41B8D5),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        onPressed: isSubmitting
                            ? null
                            : () async {
                                setDialogState(() => isSubmitting = true);

                                try {
                                  await _sendPartialProgressToServer()
                                      .timeout(const Duration(seconds: 4));
                                } catch (_) {}

                                if (!mounted) return;

                                // 1. ปิด Dialog ก่อน
                                if (Navigator.of(dialogContext).canPop()) {
                                  Navigator.of(dialogContext).pop();
                                }

                                // 2. ปิดหน้า ExerciseScreen และส่งสถานะกลับไปให้หน้า Program
                                if (Navigator.of(screenContext).canPop()) {
                                  Navigator.of(screenContext).pop({
                                    'exerciseIndex': currentExerciseIndex,
                                    'completedSets': completedSets,
                                    'currentRep': currentRep,
                                    'completedExerciseCount':
                                        currentExerciseIndex,
                                  });
                                }
                              },
                        child: Text(
                          isSubmitting ? 'กำลังบันทึก...' : 'ยืนยันพักชั่วคราว',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

  @override
  void dispose() {
    _poseSubscription?.cancel();
    _holdTimer?.cancel();
    _flutterTts.stop();
    try {
      _videoController?.removeListener(_onVideoProgress);
      _videoController?.dispose();
    } catch (_) {}
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFC7F3FD),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final screenWidth = constraints.maxWidth;
            final screenHeight = constraints.maxHeight;
            const headerHeight = 58.0;
            final finalCameraHeight = screenHeight * 0.52;

            return Column(
              children: [
                Container(
                  width: double.infinity,
                  height: headerHeight,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  color: const Color(0xFFC7F3FD),
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: _showPauseConfirmationDialog,
                        icon: const Icon(
                          Icons.arrow_back_ios_new,
                          size: 26,
                          color: Colors.black87,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          _getThaiExerciseName(prescription.exerciseName),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF1B4954),
                          ),
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      const SizedBox(width: 40),
                    ],
                  ),
                ),
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Column(
                        children: [
                          SizedBox(
                            width: screenWidth,
                            height: finalCameraHeight,
                            child: ClipRect(
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  const NativeCameraPreview(),
                                  IgnorePointer(
                                    child: CustomPaint(
                                      painter: MediaPipeSkeletonPainter(
                                        _landmarks,
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    top: 12,
                                    left: 12,
                                    child: _cameraStatusChip(),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            child: Container(
                              width: double.infinity,
                              color: const Color(0xFFC7F3FD),
                              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                              child: Column(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceEvenly,
                                children: [
                                  Flexible(
                                    child: Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFF4036),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      alignment: Alignment.center,
                                      child: SingleChildScrollView(
                                        child: Text(
                                          warningMessage.isNotEmpty
                                              ? warningMessage
                                              : 'แจ้งเตือน: พร้อมออกกำลังกาย',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 15,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Flexible(
                                    child: Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFFEB3B),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      alignment: Alignment.center,
                                      child: SingleChildScrollView(
                                        child: Text(
                                          'Feedback: $feedbackMessage',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: Colors.black87,
                                            fontSize: 15,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: _bottomCounter(
                                          title: _isWalkingOrGaitExercise()
                                              ? 'จำนวนก้าว'
                                              : 'จำนวน',
                                          value: '$currentRep/$targetRep',
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: _bottomCounter(
                                          title: 'เซต',
                                          value: '$completedSets/$targetSet',
                                        ),
                                      ),
                                    ],
                                  ),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      _exerciseCompleted
                                          ? 'ทำครบทุกท่าแล้ว'
                                          : _isResting
                                          ? 'กำลังพัก'
                                          : ((_isSquatExercise() ||
                                                    prescription.exerciseName
                                                        .toLowerCase()
                                                        .contains(
                                                          'sit_to_stand',
                                                        ) ||
                                                    prescription.exerciseName
                                                        .toLowerCase()
                                                        .contains('ลุกยืน') ||
                                                    _isCalfRaiseExercise() ||
                                                    _isToeRaiseExercise())
                                                ? 'กำลังฝึกท่า: ${_getThaiExerciseName(prescription.exerciseName)}'
                                                : 'กำลังฝึกขา$currentLeg'),
                                      style: const TextStyle(
                                        color: Color(0xFF1B4954),
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      Offstage(
                        offstage: !_isWatchingInstruction,
                        child: Container(
                          color: Colors.black,
                          child: _buildInstructionVideo(screenWidth),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildInstructionVideo(double screenWidth) {
    if (_videoErrorMessage != null) {
      return Container(
        width: screenWidth,
        color: Colors.black,
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.video_library_outlined,
                color: Colors.white,
                size: 64,
              ),
              const SizedBox(height: 20),
              Text(
                _videoErrorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _startExerciseWithoutVideo,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  child: Text('เริ่มทำท่าเลย', style: TextStyle(fontSize: 16)),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_videoLoading ||
        _videoController == null ||
        !_videoController!.value.isInitialized) {
      return Container(
        width: screenWidth,
        color: Colors.black,
        child: const Center(child: CircularProgressIndicator()),
      );
    }

    return Container(
      width: screenWidth,
      color: Colors.black,
      child: Center(
        child: AspectRatio(
          aspectRatio: _videoController!.value.aspectRatio,
          child: VideoPlayer(_videoController!),
        ),
      ),
    );
  }

  Widget _cameraStatusChip() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withAlpha(128),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _personDetected ? Icons.person : Icons.person_outline,
            color: Colors.white,
            size: 18,
          ),
          const SizedBox(width: 6),
          Text(
            _personDetected ? 'ตรวจพบ' : 'กำลังตรวจจับ',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomCounter({required String title, required String value}) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(20),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '$title: ',
              style: const TextStyle(
                color: Colors.black87,
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              value,
              style: const TextStyle(
                color: Colors.black87,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class NativeCameraPreview extends StatelessWidget {
  const NativeCameraPreview({super.key});

  @override
  Widget build(BuildContext context) {
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return const SizedBox.expand(
          child: AndroidView(
            viewType: 'camera_preview_view',
            layoutDirection: TextDirection.ltr,
          ),
        );
      case TargetPlatform.iOS:
        return const SizedBox.expand(
          child: UiKitView(
            viewType: 'camera_preview_view',
            layoutDirection: TextDirection.ltr,
          ),
        );
      default:
        return const Center(
          child: Text('Native camera preview รองรับเฉพาะ Android และ iOS'),
        );
    }
  }
}

class MediaPipeSkeletonPainter extends CustomPainter {
  final List<PoseLandmarkPoint> landmarks;
  static final Map<int, Offset> _smoothedPoints = {};

  const MediaPipeSkeletonPainter(this.landmarks);

  static const List<List<int>> connections = [
    [11, 12],
    [11, 13],
    [13, 15],
    [12, 14],
    [14, 16],
    [11, 23],
    [12, 24],
    [23, 24],
    [23, 25],
    [25, 27],
    [27, 31],
    [24, 26],
    [26, 28],
    [28, 32],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (landmarks.isEmpty) return;

    final linePaint = Paint()
      ..color = const Color(0xFF65F0C0)
      ..strokeWidth = 4.5
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final pointPaint = Paint()
      ..color = const Color(0xFFFF4B61)
      ..style = PaintingStyle.fill;

    final Map<int, Offset> currentPoints = {};
    for (int i = 0; i < landmarks.length; i++) {
      final lm = landmarks[i];
      if (lm.presence < 0.15) continue;

      final rawX = (1.0 - lm.x) * size.width;
      final rawY = lm.y * size.height;
      final rawOffset = Offset(rawX, rawY);

      if (_smoothedPoints.containsKey(i) && _smoothedPoints[i] != null) {
        final prev = _smoothedPoints[i]!;
        final smoothedX = prev.dx + 0.4 * (rawOffset.dx - prev.dx);
        final smoothedY = prev.dy + 0.4 * (rawOffset.dy - prev.dy);
        currentPoints[i] = Offset(smoothedX, smoothedY);
      } else {
        currentPoints[i] = rawOffset;
      }
    }
    _smoothedPoints.clear();
    _smoothedPoints.addAll(currentPoints);

    for (final connection in connections) {
      final startIndex = connection[0];
      final endIndex = connection[1];

      if (!currentPoints.containsKey(startIndex) ||
          !currentPoints.containsKey(endIndex)) {
        continue;
      }

      canvas.drawLine(
        currentPoints[startIndex]!,
        currentPoints[endIndex]!,
        linePaint,
      );
    }

    currentPoints.forEach((i, point) {
      if (i >= 11) {
        canvas.drawCircle(point, 5.0, pointPaint);
      }
    });
  }

  @override
  bool shouldRepaint(covariant MediaPipeSkeletonPainter oldDelegate) => true;
}
