import 'models.dart';

const _adultWords = [
  '成人',
  '色情',
  '情色',
  '擦边',
  '18禁',
  '十八禁',
  '福利姬',
  '裸聊',
  '约炮',
  '黄片',
  'av女优',
  'adult',
  'erotic',
  'nsfw',
];

bool isAdultText(String text) {
  final lower = text.toLowerCase();
  return _adultWords.any(lower.contains);
}

bool isAdultDrama(Drama drama) =>
    SourceSite.isAdult(drama.source) ||
    isAdultText([drama.title, drama.category, ...drama.tags].join(' '));

List<Drama> withoutAdultDramas(Iterable<Drama> items) =>
    items.where((drama) => !isAdultDrama(drama)).toList();
