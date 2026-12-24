class ExercisePrescription {
  final String exerciseId;
  final String exerciseName;
  final int targetReps;
  final int targetSets;
  final int holdSeconds;
  final String poseType;
  final String? referenceVideoUrl;

  const ExercisePrescription({
    required this.exerciseId,
    required this.exerciseName,
    required this.targetReps,
    required this.targetSets,
    required this.holdSeconds,
    required this.poseType,
    this.referenceVideoUrl,
  });

  // Factory สำหรับแปลง JSON ที่ดึงมาจาก Backend
  factory ExercisePrescription.fromJson(Map<String, dynamic> json) {
    return ExercisePrescription(
      exerciseId:
          json['ProgramExerciseID']?.toString() ??
          json['ExerciseID']?.toString() ??
          '',
      exerciseName: json['Exercise_Name'] ?? '',
      targetReps: json['Target_Reps'] ?? 10,
      targetSets: json['Target_Sets'] ?? 1,
      holdSeconds: 10, // ค่าเริ่มต้นสำหรับการค้างท่า
      poseType: json['Pose_Type'] ?? 'knee_bend',
      referenceVideoUrl: json['Reference_Video_URL'],
    );
  }
}
