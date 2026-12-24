import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import 'api_config.dart';
import 'exercise_prescription.dart';
import 'exercise_screen.dart';
import 'history_screen.dart';
import 'progress_analytics.dart';
import 'userprofile.dart';

class Program extends StatefulWidget {
  final String patientName;
  final String patientId;

  const Program({
    super.key,
    required this.patientName,
    required this.patientId,
  });

  @override
  State<Program> createState() => _ProgramState();
}

class _ProgramState extends State<Program> {
  int _selectedIndex = 0;

  bool hasProgram = false;
  bool isLoading = true;
  List<dynamic> programList = []; //เก็บรายการโปรแกรมที่ดึงมาจากฐานข้อมูล

  //ตัวแปรนับจำนวนท่าที่ทำเสร็จแล้ว
  int completedExerciseCount = 0;

  int serverProgressCount = 0;
  int serverCompletedCount = 0;

  //ตัวแปรจดจำสถานะที่ผู้ป่วยทำค้างไว้
  int savedExerciseIndex = 0;
  int savedCompletedSets = 0;
  int savedCurrentRep = 0;

  //ตัวแปรเก็บไฟล์รูปโปรไฟล์ที่บันทึกไว้
  File? _profileImageFile;
  //1จุดเริ่มต้น
  @override
  void initState() {
    super.initState();
    _checkAndResetDailyProgress(); // เพิ่มฟังก์ชันเช็กและรีเซ็ตค่าเมื่อขึ้นวันใหม่
    _loadProgramProfileImage(); // โหลดรูปโปรไฟล์ที่เคยเซฟไว้
    _loadProgress(); // โหลดความคืบหน้าที่บันทึกไว้ในเครื่อง
    fetchPatientProgram(widget.patientId);
  }

  //ฟังก์ชันเช็กและรีเซ็ตความคืบหน้าเมื่อขึ้นวันใหม่
  Future<void> _checkAndResetDailyProgress() async {
    final prefs = await SharedPreferences.getInstance();
    String todayStr = DateTime.now().toIso8601String().split('T')[0];
    String lastSavedDate =
        prefs.getString('lastSavedDate_${widget.patientId}') ?? '';

    if (lastSavedDate != todayStr) {
      setState(() {
        completedExerciseCount = 0;
      });
      await prefs.setInt('completedExerciseCount_${widget.patientId}', 0);
      await prefs.setString('lastSavedDate_${widget.patientId}', todayStr);
    }
  }

  //ปรับฟังก์ชันดึงรูปโปรไฟล์
  Future<void> _loadProgramProfileImage() async {
    final String url =
        '${ApiConfig.baseUrl}/api/doctor/patient/${widget.patientId}';
    try {
      final response = await http.get(Uri.parse(url));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['Profile_Image'] != null &&
            data['Profile_Image'].toString().isNotEmpty) {
          String base64Str = data['Profile_Image'];
          if (base64Str.contains(',')) {
            base64Str = base64Str.split(',').last;
          }
          List<int> imageBytes = base64Decode(base64Str);
          final tempDir = Directory.systemTemp;
          final tempFile = File(
            '${tempDir.path}/profile_${widget.patientId}.jpg',
          );
          await tempFile.writeAsBytes(imageBytes);

          setState(() {
            _profileImageFile = tempFile;
          });
        }
      }
    } catch (e) {
      debugPrint('โหลดรูปหน้าหลักไม่สำเร็จ: $e');
    }
  }

  //ฟังก์ชันบันทึกความคืบหน้าลงหน่วยความจำเครื่อง
  Future<void> _saveProgress(int count) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('completedExerciseCount_${widget.patientId}', count);
  }

  //ข้อมูลความคืบหน้าที่เคยบันทึกไว้
  Future<void> _loadProgress() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      completedExerciseCount =
          prefs.getInt('completedExerciseCount_${widget.patientId}') ?? 0;
    });
  }

  //2ข้อมูลโปรแกรม
  Future<void> fetchPatientProgram(String patientId) async {
    final String url = '${ApiConfig.baseUrl}/api/patient/program/$patientId';
    try {
      final response = await http.get(Uri.parse(url));

      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);

        int calculatedCount = 0;
        int foundIncompleteIndex = 0;
        int currentRepCount = 0;
        bool foundFirstIncomplete = false;

        //  วนลูปเช็กแต่ละท่าเพื่อหาว่าท่าไหนทำเสร็จแล้ว และท่าไหนกำลังค้างอยู่
        for (int i = 0; i < data.length; i++) {
          var item = data[i];
          int targetReps = item['Target_Reps'] ?? 10;
          int completedReps = item['Completed_Reps'] ?? 0;

          if (item['isCompleted'] == 1 || completedReps >= targetReps) {
            calculatedCount++;
          } else {
            // ถ้าเจอท่าที่ยังไม่เสร็จกำลังทำค้างอยู่ให้เก็บบันทึกและจำนวนRepsที่ทำไปแล้วไว้
            if (!foundFirstIncomplete) {
              foundIncompleteIndex = i;
              currentRepCount = completedReps; // ดึงจำนวน reps ที่ทำค้างไว้
              foundFirstIncomplete = true;
            }
          }
        }
        //3อัปเดตค่าตัวแปร เช่น รายการท่าออกกำลังกาย
        setState(() {
          programList = data;
          hasProgram = data.isNotEmpty;
          completedExerciseCount = calculatedCount > data.length
              ? data.length
              : calculatedCount;

          // เซฟตำแหน่งท่าที่ค้างและจำนวน Reps ที่ทำค้างไว้เพื่อส่งต่อให้หน้าออกกำลังกาย
          savedExerciseIndex = foundFirstIncomplete
              ? foundIncompleteIndex
              : (data.isNotEmpty ? data.length - 1 : 0);
          savedCurrentRep = currentRepCount;

          isLoading = false;
        });

        _saveProgress(completedExerciseCount);
      } else {
        setState(() {
          hasProgram = false;
          isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดในการดึงโปรแกรม: $e');
      setState(() {
        hasProgram = false;
        isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFC7F3FD),
      body: SafeArea(
        child: isLoading
            ? const Center(
                child: CircularProgressIndicator(color: Color(0xFF4285F4)),
              )
            : SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 1. แถบด้านบน
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 15,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            InkWell(
                              onTap: () async {
                                await Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (context) => UserProfile(
                                      patientId: widget.patientId,
                                      patientName: widget.patientName,
                                    ),
                                  ),
                                );

                                _loadProgramProfileImage();
                              },
                              borderRadius: BorderRadius.circular(30),
                              child: Padding(
                                padding: const EdgeInsets.all(4.0),
                                child: CircleAvatar(
                                  radius: 24,
                                  backgroundColor: Colors.white,
                                  backgroundImage: _profileImageFile != null
                                      ? FileImage(_profileImageFile!)
                                      : null,
                                  child: _profileImageFile == null
                                      ? const Icon(
                                          Icons.account_circle_outlined,
                                          size: 32,
                                          color: Color(0xFF4285F4),
                                        )
                                      : null,
                                ),
                              ),
                            ),
                            const Text(
                              'ReMotion Rehab',
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF4CC2ED),
                              ),
                            ),
                            const SizedBox(width: 32),
                          ],
                        ),
                      ),

                      // 2.ข้อความต้อนรับ
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'สวัสดีครับ, ${widget.patientName}',
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                                color: Colors.black,
                              ),
                            ),
                            const SizedBox(height: 5),
                            const Text(
                              'เริ่มต้นโปรแกรม',
                              style: TextStyle(
                                fontSize: 16,
                                color: Colors.black54,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 5),
                            const Text(
                              'โปรแกรมของคุณ',
                              style: TextStyle(
                                fontSize: 18,
                                color: Colors.black,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 15),

                      // 3.เช็กว่ามีโปรแกรมจากฐานข้อมูล
                      hasProgram ? _buildProgramContent() : _buildEmptyState(),
                    ],
                  ),
                ),
              ),
      ),

      // 4. เมนูด้านล่าง
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _selectedIndex,
        onTap: (index) async {
          if (index == _selectedIndex) return;

          setState(() {
            _selectedIndex = index;
          });

          if (index == 0) {
            // หน้า Home คงสถานะเดิมไว้
          } else if (index == 1) {
            final result = await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => ProgressAnalyticsScreen(
                  patientId: widget.patientId,
                  patientName: widget.patientName,
                ),
              ),
            );
            if (result != null && result is int) {
              setState(() {
                completedExerciseCount = result;
                _saveProgress(completedExerciseCount);
              });
            }
          } else if (index == 2) {
            final result = await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => HistoryScreen(
                  patientId: widget.patientId,
                  patientName: widget.patientName,
                ),
              ),
            );
            if (result != null && result is int) {
              setState(() {
                completedExerciseCount = result;
                _saveProgress(completedExerciseCount);
              });
            }
          }
        },
        selectedItemColor: const Color.fromARGB(255, 125, 179, 245),
        unselectedItemColor: const Color.fromARGB(137, 43, 134, 252),
        showSelectedLabels: false,
        showUnselectedLabels: false,
        iconSize: 40,
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.home_outlined),
            activeIcon: Icon(Icons.home),
            label: 'Home',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.analytics_outlined),
            activeIcon: Icon(Icons.analytics),
            label: 'Progress',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.calendar_month_outlined),
            activeIcon: Icon(Icons.calendar_month),
            label: 'Calendar',
          ),
        ],
      ),
    );
  }

  // หน้าจอแสดงผลเมื่อ ยังไม่มีโปรแกรม
  Widget _buildEmptyState() {
    return Container(
      margin: const EdgeInsets.all(20),
      padding: const EdgeInsets.all(30),
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withValues(alpha: 0.1),
            spreadRadius: 1,
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: const [
          Icon(Icons.folder_off_outlined, size: 80, color: Colors.black26),
          SizedBox(height: 16),
          Text(
            'ยังไม่มีโปรแกรมกายภาพ',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: Colors.black54,
            ),
          ),
          SizedBox(height: 8),
          Text(
            'กรุณารอแพทย์ประเมิน\nและจัดโปรแกรมให้คุณ',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: Colors.black38),
          ),
        ],
      ),
    );
  }

  // หน้าจอแสดงผลเมื่อมีโปรแกรมจากฐานข้อมูลแล้ว
  Widget _buildProgramContent() {
    List<ExercisePrescription> prescriptions = programList.map((item) {
      return ExercisePrescription.fromJson(item);
    }).toList();

    bool isAllCompleted =
        programList.isNotEmpty && completedExerciseCount >= programList.length;

    return Column(
      children: [
        // 1.กล่องสรุปด้านบน
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 20),
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'โปรแกรมวันนี้: รักษาและฟื้นฟูร่างกาย',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 15),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        width: 60,
                        height: 60,
                        child: CircularProgressIndicator(
                          //แสดงกราฟวงกลม
                          value: programList.isNotEmpty
                              ? completedExerciseCount / programList.length
                              : 0.0,
                          strokeWidth: 6,
                          backgroundColor: const Color(0xFFEEEEEE),
                          color: const Color(0xFF4285F4),
                        ),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            //ข้อความตัวเลขแสดงความคืบหน้า
                            '$completedExerciseCount/${programList.length}',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const Text('สำเร็จ', style: TextStyle(fontSize: 10)),
                        ],
                      ),
                    ],
                  ),
                  ElevatedButton(
                    onPressed: isAllCompleted
                        ? null
                        : () async {
                            final result = await Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (context) => ExerciseScreen(
                                  prescriptions: prescriptions,
                                  patientId: widget.patientId,
                                  patientName: widget.patientName,
                                  initialIndex: completedExerciseCount,
                                  initialSet: savedCompletedSets,
                                  initialRep: savedCurrentRep,
                                  initialSeconds: 0,
                                  onExerciseFinished: (completedCount) {
                                    setState(() {
                                      completedExerciseCount = completedCount;
                                      _saveProgress(
                                        completedExerciseCount,
                                      ); // บันทึกลงเครื่องทันที
                                    });
                                  },
                                  onComplete: () {
                                    setState(() {
                                      completedExerciseCount =
                                          programList.length;
                                      _saveProgress(completedExerciseCount);
                                    });
                                  },
                                ),
                              ),
                            );

                            // รับผลลัพธ์จากหน้าออกกำลังกาย
                            if (result != null &&
                                result is Map<String, dynamic>) {
                              setState(() {
                                savedExerciseIndex =
                                    result['exerciseIndex'] ?? 0;
                                savedCompletedSets =
                                    result['completedSets'] ?? 0;
                                savedCurrentRep = result['currentRep'] ?? 0;

                                if (result.containsKey(
                                  'completedExerciseCount',
                                )) {
                                  completedExerciseCount =
                                      result['completedExerciseCount'];
                                  _saveProgress(
                                    completedExerciseCount,
                                  ); // บันทึกลงเครื่อง
                                }
                              });
                            } else if (result != null && result is int) {
                              setState(() {
                                completedExerciseCount = result;
                                _saveProgress(completedExerciseCount);
                              });
                            }
                          },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isAllCompleted
                          ? Colors.grey
                          : const Color(0xFF4285F4),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                      elevation: 0,
                    ),
                    child: Text(
                      isAllCompleted ? 'เสร็จสิ้นแล้ว' : 'เริ่มเลย',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        const SizedBox(height: 15),

        // 2. รายการท่าออกกำลังกาย
        ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: programList.length,
          itemBuilder: (context, index) {
            final item = programList[index];

            final exerciseName = item['Exercise_Name'] ?? 'ท่าออกกำลังกาย';
            final targetReps = item['Target_Reps'] ?? 10;
            final targetSets = item['Target_Sets'] ?? 3;
            final videoUrl = item['Reference_Video_URL'] ?? '';

            bool isItemCompleted = index < completedExerciseCount;
            bool isCurrent = index == completedExerciseCount;

            return Container(
              margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: Colors.grey.withValues(alpha: 0.1),
                    spreadRadius: 1,
                    blurRadius: 3,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              child: Row(
                children: [
                  ProgramVideoThumbnail(
                    videoUrl: videoUrl,
                    exerciseName: exerciseName,
                  ),
                  const SizedBox(width: 15),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${index + 1}. $exerciseName',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          '$targetSets เซท , $targetReps ครั้ง',
                          style: const TextStyle(
                            fontSize: 13,
                            color: Colors.black54,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: isItemCompleted
                          ? Colors.green
                          : (isCurrent ? Colors.amber[700] : Colors.grey[400]),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      isItemCompleted
                          ? 'สำเร็จแล้ว'
                          : (isCurrent ? 'กำลังทำ' : 'ยังไม่ได้ทำ'),
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

// วิดีโอภาพปกนิ่ง
class ProgramVideoThumbnail extends StatefulWidget {
  final String? videoUrl;
  final String exerciseName; // ส่งชื่อท่ามาเช็กพื่อความชัวร์

  const ProgramVideoThumbnail({
    super.key,
    this.videoUrl,
    required this.exerciseName,
  });

  @override
  State<ProgramVideoThumbnail> createState() => _ProgramVideoThumbnailState();
}

class _ProgramVideoThumbnailState extends State<ProgramVideoThumbnail> {
  VideoPlayerController? _controller;
  bool _isInitialized = false;
  bool _hasError = false;

  @override
  void initState() {
    super.initState();
    _initVideo();
  }

  void _initVideo() {
    String name = widget.exerciseName.toLowerCase();
    String url = (widget.videoUrl ?? '').toLowerCase();

    // เลือกไฟล์วิดีโอในassetsให้ตรงกับชื่อท่า
    String fileName = 'standing_knee_raise.mp4';

    if (name.contains('heel_toe') || url.contains('heel_toe')) {
      fileName = 'heel_toe_walking.mp4';
    } else if (name.contains('gait') ||
        name.contains('toe_walk') ||
        url.contains('gait')) {
      fileName = 'gait_toe_walk.mp4';
    } else if (name.contains('calf_raises') || url.contains('calf_raises')) {
      fileName = 'calf_raises.mp4';
    } else if (name.contains('heel_raise') || url.contains('heel_raise')) {
      fileName = 'heel_raise.mp4';
    } else if (name.contains('hamstring') || url.contains('hamstring')) {
      fileName = 'hamstring_curls.mp4';
    } else if (name.contains('side_leg') || url.contains('side_leg')) {
      fileName = 'side_leg_raise.mp4';
    } else if (name.contains('standing_knee') ||
        url.contains('standing_knee')) {
      fileName = 'standing_knee_raise.mp4';
    } else if (name.contains('seated') || url.contains('seated')) {
      fileName = 'seated_knee_extensions.mp4';
    } else if (name.contains('sit_to_stand') || url.contains('sit_to_stand')) {
      fileName = 'sit_to_stand.mp4';
    } else if (name.contains('squat') || url.contains('squat')) {
      fileName = 'squat.mp4';
    } else if (name.contains('step_touch') || url.contains('step_touch')) {
      fileName = 'step_touch.mp4';
    } else if (name.contains('toe_raise') || url.contains('toe_raise')) {
      fileName = 'toe_raise.mp4';
    }

    _controller = VideoPlayerController.asset('assets/videos/$fileName')
      ..initialize()
          .then((_) {
            if (mounted) {
              setState(() {
                _isInitialized = true;
              });
              _controller?.setLooping(false);
              _controller?.setVolume(0.0);
              _controller?.seekTo(Duration.zero);
              _controller?.pause();
            }
          })
          .catchError((error) {
            debugPrint('❌ โหลดวิดีโอ $fileName ไม่สำเร็จ: $error');
            if (mounted) {
              setState(() {
                _hasError = true;
              });
            }
          });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 60,
        height: 60,
        child: (_isInitialized && !_hasError && _controller != null)
            ? FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: 100,
                  height: 100 / _controller!.value.aspectRatio,
                  child: VideoPlayer(_controller!),
                ),
              )
            : Container(
                color: Colors.grey[200],
                child: const Center(
                  child: Icon(
                    Icons.movie_outlined,
                    color: Colors.grey,
                    size: 28,
                  ),
                ),
              ),
      ),
    );
  }
}
