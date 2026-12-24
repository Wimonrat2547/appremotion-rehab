import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart'; // 🟢 เพิ่มบรรทัดนี้เพื่อแก้ปัญหา Error แดง
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'signin.dart';

class UserProfile extends StatefulWidget {
  final String patientId;
  final String patientName;

  const UserProfile({
    Key? key,
    required this.patientId,
    required this.patientName,
  }) : super(key: key);

  @override
  State<UserProfile> createState() => _UserProfileState();
}

class _UserProfileState extends State<UserProfile> {
  bool isLoading = true;
  String symptom = 'กำลังโหลดข้อมูล...';
  String firstName = '';
  String lastName = '';
  String startDate = 'กำลังโหลด...';
  String endDate = 'กำลังโหลด...';

  File? _imageFile;
  final ImagePicker _picker = ImagePicker();

  @override
  void initState() {
    super.initState();
    firstName = widget.patientName;
    _loadSavedImage();
    fetchPatientDetails(widget.patientId);
  }

  Future<void> _loadSavedImage() async {
    final prefs = await SharedPreferences.getInstance();
    String? savedPath = prefs.getString('profile_image_${widget.patientId}');
    if (savedPath != null && File(savedPath).existsSync()) {
      setState(() {
        _imageFile = File(savedPath);
      });
    }
  }

  // ฟังก์ชันแปลงวันที่ให้ตรงกับเวลาท้องถิ่น
  String formatLocalDate(String? dateStr) {
    if (dateStr == null || dateStr == '-' || dateStr.isEmpty) return '-';
    try {
      DateTime parsedDate = DateTime.parse(dateStr).toLocal();
      return "${parsedDate.year.toString().padLeft(4, '0')}-${parsedDate.month.toString().padLeft(2, '0')}-${parsedDate.day.toString().padLeft(2, '0')}";
    } catch (e) {
      return dateStr.length >= 10 ? dateStr.substring(0, 10) : dateStr;
    }
  }

  Future<void> fetchPatientDetails(String patientId) async {
    final String url = '${ApiConfig.baseUrl}/api/doctor/patient/$patientId';

    try {
      final response = await http.get(Uri.parse(url));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        File? loadedImage;
        if (data['Profile_Image'] != null &&
            data['Profile_Image'].toString().isNotEmpty) {
          try {
            String base64Str = data['Profile_Image'];
            if (base64Str.contains(',')) {
              base64Str = base64Str.split(',').last;
            }
            List<int> imageBytes = base64Decode(base64Str);

            final tempDir = Directory.systemTemp;
            final tempFile = File('${tempDir.path}/profile_$patientId.jpg');
            await tempFile.writeAsBytes(imageBytes);
            loadedImage = tempFile;
          } catch (e) {
            print('แปลงรูปภาพไม่สำเร็จ: $e');
          }
        }

        setState(() {
          symptom =
              data['Medical_Condition'] ??
              data['Baseline_Assessment'] ??
              'ไม่มีข้อมูลอาการ';

          firstName = data['First_Name'] ?? widget.patientName;
          lastName = data['Last_Name'] ?? '';

          startDate = formatLocalDate(data['Start_Date']);
          endDate = formatLocalDate(data['End_Date']);

          if (loadedImage != null) {
            _imageFile = loadedImage;
          }

          isLoading = false;
        });
      } else {
        setState(() {
          symptom = 'ไม่พบข้อมูลจากระบบ';
          startDate = '-';
          endDate = '-';
          isLoading = false;
        });
      }
    } catch (e) {
      print('เกิดข้อผิดพลาดในการดึงข้อมูล: $e');
      setState(() {
        symptom = 'เกิดข้อผิดพลาดในการเชื่อมต่อ';
        startDate = '-';
        endDate = '-';
        isLoading = false;
      });
    }
  }

  // ฟังก์ชันเลือกและบันทึกรูปภาพ
  Future<void> _changeProfilePicture() async {
    try {
      final XFile? pickedFile = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 60,
      );

      if (pickedFile != null) {
        File imageFile = File(pickedFile.path);

        setState(() {
          _imageFile = imageFile;
        });

        List<int> imageBytes = await imageFile.readAsBytes();
        String base64Image = base64Encode(imageBytes);

        final String url =
            '${ApiConfig.baseUrl}/api/patient/profile-image/${widget.patientId}';
        final response = await http.put(
          Uri.parse(url),
          headers: {"Content-Type": "application/json"},
          body: jsonEncode({'profileImage': base64Image}),
        );

        if (response.statusCode == 200) {
          print('✅ อัปโหลดและบันทึกรูปโปรไฟล์ลงฐานข้อมูลสำเร็จ');
        } else {
          print('❌ บันทึกรูปไม่สำเร็จ: ${response.body}');
        }
      }
    } catch (e) {
      print('❌ เกิดข้อผิดพลาดในการเลือกรูปภาพ: $e');
    }
  }

  // ฟังก์ชันสำหรับออกจากระบบ
  Future<void> _logout(BuildContext context) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (context) => const Signin()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF0F8FF),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        centerTitle: true,
        title: const Text(
          'ข้อมูลส่วนตัวผู้ป่วย',
          style: TextStyle(
            color: Colors.black87,
            fontWeight: FontWeight.bold,
            fontSize: 18,
          ),
        ),
        iconTheme: const IconThemeData(color: Colors.black87),
      ),
      body: SafeArea(
        child: isLoading
            ? const Center(
                child: CircularProgressIndicator(color: Color(0xFF4285F4)),
              )
            : SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.blue.withOpacity(0.08),
                            spreadRadius: 3,
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Column(
                        children: [
                          Stack(
                            children: [
                              Container(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: const Color(0xFF4285F4),
                                    width: 3,
                                  ),
                                ),
                                child: CircleAvatar(
                                  radius: 50,
                                  backgroundColor: const Color(0xFFE3F2FD),
                                  backgroundImage: _imageFile != null
                                      ? FileImage(_imageFile!)
                                      : null,
                                  child: _imageFile == null
                                      ? const Icon(
                                          Icons.person,
                                          size: 60,
                                          color: Color(0xFF4285F4),
                                        )
                                      : null,
                                ),
                              ),
                              Positioned(
                                bottom: 0,
                                right: 0,
                                child: InkWell(
                                  onTap: _changeProfilePicture,
                                  child: Container(
                                    padding: const EdgeInsets.all(8),
                                    decoration: const BoxDecoration(
                                      color: Color(0xFF4285F4),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(
                                      Icons.camera_alt,
                                      size: 18,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Text(
                            '$firstName $lastName'.trim(),
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: Colors.black87,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.grey[100],
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              'User ID: ${widget.patientId}',
                              style: const TextStyle(
                                fontSize: 13,
                                color: Colors.black54,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 20),
                            child: Divider(height: 1, color: Color(0xFFEEEEEE)),
                          ),
                          _buildInfoRow(
                            Icons.medical_services_outlined,
                            'อาการที่แจ้งแพทย์',
                            symptom,
                          ),
                          const SizedBox(height: 16),
                          _buildInfoRow(
                            Icons.play_circle_outline,
                            'เริ่มต้นโปรแกรม',
                            startDate,
                          ),
                          const SizedBox(height: 16),
                          _buildInfoRow(
                            Icons.flag_outlined,
                            'วันสิ้นสุดโปรแกรม',
                            endDate,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 30),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: ElevatedButton(
                        onPressed: () => _logout(context),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.redAccent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          elevation: 2,
                        ),
                        child: const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.logout_rounded, size: 20),
                            SizedBox(width: 8),
                            Text(
                              'ออกจากระบบ',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildInfoRow(IconData icon, String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: const Color(0xFF4285F4)),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
              color: Colors.black54,
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 14,
              color: Colors.black87,
            ),
          ),
        ),
      ],
    );
  }
}