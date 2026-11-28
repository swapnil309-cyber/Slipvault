import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:intl/intl.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SlipVaultApp());
}

class SlipVaultApp extends StatelessWidget {
  const SlipVaultApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SlipVault',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF0F766E),
        scaffoldBackgroundColor: const Color(0xFFF8FAFC),
      ),
      home: const VaultHomeScreen(),
    );
  }
}

class VaultDocument {
  final String id;
  final String title;
  final String category;
  final String amount;
  final DateTime createdAt;
  final DateTime? expiryDate;
  final String ocrText;
  final String? imagePath;

  VaultDocument({
    required this.id,
    required this.title,
    required this.category,
    required this.amount,
    required this.createdAt,
    this.expiryDate,
    this.ocrText = '',
    this.imagePath,
  });

  int? get daysLeft {
    if (expiryDate == null) return null;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final exp = DateTime(expiryDate!.year, expiryDate!.month, expiryDate!.day);
    return exp.difference(today).inDays;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'category': category,
        'amount': amount,
        'createdAt': createdAt.toIso8601String(),
        'expiryDate': expiryDate?.toIso8601String(),
        'ocrText': ocrText,
        'imagePath': imagePath,
      };

  factory VaultDocument.fromJson(Map<String, dynamic> json) => VaultDocument(
        id: json['id'],
        title: json['title'],
        category: json['category'],
        amount: json['amount'],
        createdAt: DateTime.parse(json['createdAt']),
        expiryDate: json['expiryDate'] != null
            ? DateTime.parse(json['expiryDate'])
            : null,
        ocrText: json['ocrText'] ?? '',
        imagePath: json['imagePath'],
      );
}

class VaultHomeScreen extends StatefulWidget {
  const VaultHomeScreen({super.key});

  @override
  State<VaultHomeScreen> createState() => _VaultHomeScreenState();
}

class _VaultHomeScreenState extends State<VaultHomeScreen> {
  static const int freeLimit = 15;
  bool isPro = false;
  bool isLoading = true;
  String selectedCategory = 'All';
  String searchQuery = '';

  final List<String> categories = [
    'All',
    'Warranties',
    'Medical',
    'Bills',
    'IDs',
  ];

  List<VaultDocument> _documents = [];

  @override
  void initState() {
    super.initState();
    _loadVaultData();
  }

  Future<void> _loadVaultData() async {
    final prefs = await SharedPreferences.getInstance();
    final savedPro = prefs.getBool('slipvault_is_pro') ?? false;
    final rawList = prefs.getStringList('slipvault_docs');

    if (rawList != null) {
      setState(() {
        isPro = savedPro;
        _documents = rawList
            .map((e) => VaultDocument.fromJson(jsonDecode(e)))
            .toList();
        isLoading = false;
      });
    } else {
      _documents = [
        VaultDocument(
          id: 'welcome_1',
          title: 'Sample: Phone Warranty Card',
          category: 'Warranties',
          amount: '\$899.00',
          createdAt: DateTime.now(),
          expiryDate: DateTime.now().add(const Duration(days: 18)),
          ocrText: 'Tap + Add Slip below to scan your own real receipts & warranties!',
        ),
      ];
      await _saveVaultData();
      setState(() {
        isPro = savedPro;
        isLoading = false;
      });
    }
  }

  Future<void> _saveVaultData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('slipvault_is_pro', isPro);
    final encoded = _documents.map((d) => jsonEncode(d.toJson())).toList();
    await prefs.setStringList('slipvault_docs', encoded);
  }

  List<VaultDocument> get _filteredDocs {
    return _documents.where((doc) {
      final matchesCat =
          selectedCategory == 'All' || doc.category == selectedCategory;
      final q = searchQuery.toLowerCase();
      final matchesSearch = doc.title.toLowerCase().contains(q) ||
          doc.ocrText.toLowerCase().contains(q) ||
          doc.amount.toLowerCase().contains(q);
      return matchesCat && matchesSearch;
    }).toList();
  }

  List<VaultDocument> get _expiringSoonDocs {
    return _documents
        .where((doc) => doc.daysLeft != null && doc.daysLeft! <= 30)
        .toList()
      ..sort((a, b) => a.daysLeft!.compareTo(b.daysLeft!));
  }

  Future<String> _saveImagePermanently(String tempPath) async {
    final dir = await getApplicationDocumentsDirectory();
    final fileName = 'slip_${DateTime.now().millisecondsSinceEpoch}.jpg';
    final savedFile = await File(tempPath).copy('${dir.path}/$fileName');
    return savedFile.path;
  }

  Future<String> _runOfflineOcr(String imagePath) async {
    final inputImage = InputImage.fromFilePath(imagePath);
    final textRecognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final RecognizedText recognizedText =
          await textRecognizer.processImage(inputImage);
      return recognizedText.text;
    } catch (e) {
      return '';
    } finally {
      await textRecognizer.close();
    }
  }

  void _openAddSheet() {
    if (!isPro && _documents.length >= freeLimit) {
      _showProPaywall();
      return;
    }

    final titleCtrl = TextEditingController();
    final amountCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    String chosenCategory = 'Warranties';
    int? expiryDays = 365;
    String? capturedImagePath;
    bool isScanning = false;

    Future<void> captureAndScan(
        ImageSource source, StateSetter setModalState) async {
      final picker = ImagePicker();
      final XFile? photo = await picker.pickImage(
        source: source,
        imageQuality: 85,
      );
      if (photo == null) return;

      setModalState(() => isScanning = true);

      final permanentPath = await _saveImagePermanently(photo.path);
      final extractedText = await _runOfflineOcr(permanentPath);

      final lines = extractedText
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.length > 2)
          .toList();

      setModalState(() {
        capturedImagePath = permanentPath;
        notesCtrl.text = extractedText;
        if (titleCtrl.text.trim().isEmpty && lines.isNotEmpty) {
          titleCtrl.text = lines.first;
        }
        isScanning = false;
      });
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => SingleChildScrollView(
          padding: EdgeInsets.only(
            left: 20,
            right: 20
