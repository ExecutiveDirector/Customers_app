import 'package:flutter/material.dart';
import 'package:aquagas/theme/app_colors.dart';

class LegalPolicyScreen extends StatelessWidget {
  const LegalPolicyScreen({super.key, required this.policy});
  final String policy;

  static const Map<String, Map<String, String>> _content = {
    'privacy': {
      'title': 'Privacy Policy',
      'intro': 'How AquaGas handles your personal information when you use the customer app and related services.',
      '1. Information we collect': 'We may collect your name, phone number, email, account details, delivery address, device location when permission is granted, order and item details, payment status and transaction references, support messages and attachments, ratings, and device/app diagnostics. We do not ask for or intentionally store your M-PESA PIN, card security code or full payment credentials.',
      '2. Why we use it': 'We use information to create and secure accounts, show nearby outlets, confirm and deliver orders, process payments and refunds through payment partners, maintain order and wallet records, respond to support requests, investigate fraud or safety issues, improve the app and meet legal obligations.',
      '3. Location and permissions': 'Location helps identify nearby outlets, determine delivery availability and support fulfilment. You can disable location permission in your device settings, although location-based features may then be limited. Device diagnostics may be used to maintain app reliability and security.',
      '4. Sharing': 'We share only what is needed with participating vendors, assigned riders, customer-support staff, payment providers and technology providers that operate hosting, authentication, storage, communications, analytics and error reporting. We may disclose information to authorities where required by law or necessary to protect people or the service. We do not sell personal information.',
      '5. Transfers and security': 'Some service providers may process information outside Kenya. Where applicable, AquaGas will use safeguards required by Kenyan data-protection law. We use appropriate technical and organisational controls, but no digital system is completely secure. Protect your password and report suspected unauthorised access promptly.',
      '6. Retention': 'We retain information only as long as reasonably necessary for service delivery, support, dispute handling, fraud prevention and statutory record-keeping. Retention varies by record type and legal requirements.',
      '7. Your rights': 'Subject to applicable law, you may request access, correction, deletion where permitted, restriction or objection to certain processing, information about use of your data, and withdrawal of consent where processing relies on consent. You may complain to the Office of the Data Protection Commissioner in Kenya. We may verify your identity and retain records where law requires.',
      '8. Children and updates': 'The service is intended for people legally able to enter transactions. Contact us if a child has supplied information without appropriate authority. We may update this policy and publish the latest effective date in the app.',
      'Contact': 'For privacy requests, email info@aquagas.co.ke with “Privacy Request” in the subject line or call +254 710 820 666. Nairobi, Kenya.'
    },
    'terms': {
      'title': 'Terms of Service',
      'intro': 'These terms apply when you create an account, browse, place an order or use the AquaGas customer application.',
      '1. Service and eligibility': 'AquaGas provides a digital platform to discover participating outlets and order LPG cylinders, refills, accessories and related household goods with delivery. You must be legally capable of entering a transaction and provide accurate account, contact and delivery details.',
      '2. Account security': 'Keep your password, one-time codes and device secure. You are responsible for activity through your account unless you promptly report suspected unauthorised use. We may verify details or restrict access where reasonably necessary to protect customers, vendors, riders or the platform.',
      '3. Orders and availability': 'Listings, prices, stock and delivery estimates may change as vendors update information. An order request is not accepted until confirmed by the platform or vendor. We may contact you about unavailable items, substitutions, address clarification or revised delivery arrangements; you may decline a proposed change.',
      '4. Payment': 'Prices and delivery fees are shown before checkout and are normally in Kenya shillings. Payment options are those displayed in the app and may be processed by an authorised payment partner. Follow secure provider prompts. Never share your M-PESA PIN or one-time password with a rider, vendor or AquaGas representative. A payment prompt alone is not proof that an order was paid.',
      '5. Delivery': 'Provide a complete address, reachable phone number and safe access instructions. Delivery estimates may be affected by traffic, weather, stock and other circumstances. An authorised recipient should be available. Do not ask a rider to perform unsafe handling, installation or work outside the agreed delivery service.',
      '6. LPG and product safety': 'Use cylinders, regulators, hoses and appliances according to supplier instructions and applicable safety guidance. Do not tamper with seals, valves or cylinders. If you suspect a leak, keep away from ignition sources, ventilate if safe, avoid operating electrical switches and contact emergency services or a qualified gas professional.',
      '7. Cancellation and refunds': 'Cancellation depends on order status and whether preparation or dispatch has begun. If in-app cancellation is unavailable, contact support promptly. Refund eligibility, assessment and repayment are governed by the Refund Policy available in this app and at aquagas.co.ke/refund. Nothing removes rights that cannot lawfully be excluded under Kenyan law.',
      '8. Acceptable use and availability': 'Use the app lawfully and respectfully. Do not misuse promotions or payment flows, interfere with security, scrape or disrupt the service. We work to keep the platform available and accurate but do not promise uninterrupted or error-free operation.',
      '9. Liability and governing law': 'Nothing in these terms excludes liability for fraud, wilful misconduct, death or personal injury caused by negligence, or consumer rights that cannot lawfully be excluded. These terms are governed by Kenyan law and disputes are subject to Kenyan courts, without limiting mandatory consumer rights.',
      '10. Changes and contact': 'We may update these terms and publish the latest effective date. Questions: info@aquagas.co.ke or +254 710 820 666, Nairobi, Kenya.'
    },
    'refund': {
      'title': 'Refund & Cancellation Policy',
      'intro': 'A clear guide to cancellations, product issues, delivery-fee adjustments and repayment of AquaGas orders.',
      '1. Raise an issue quickly': 'Contact us if an order was not delivered, is incomplete, contains the wrong item, is damaged or unsafe, or payment was taken but the order was not completed. Include your order number, checkout phone number, payment reference, explanation and helpful evidence. Report LPG safety concerns immediately.',
      '2. Cancellation': 'You may request cancellation while an order is pending or confirmed and has not been dispatched or otherwise committed for fulfilment. We check the live order status and confirm whether cancellation is possible. Once preparation or dispatch has materially begun, cancellation may not be possible; contact support and we will assess the facts and your legal rights.',
      '3. When a refund may apply': 'A refund may be appropriate where payment succeeded but an order was not accepted or delivered; an order was cancelled and repayment is due; an item was not supplied; the wrong or materially different item was supplied; an item arrived damaged or defective; a paid delivery service was not provided; or a duplicate/incorrect charge is verified.',
      '4. Returns and safety': 'Contact support before returning a wrong, damaged, defective or unsafe item so we can advise on safe handling. Never transport, open, repair or tamper with a suspected leaking LPG cylinder. Some opened, used, customised or perishable goods may not be returnable for safety or hygiene reasons unless faulty, unsafe, misdescribed or protected by law. Statutory rights remain unaffected.',
      '5. Delivery fees': 'A delivery fee may be refunded where the delivery service was not provided or the failure was attributable to fulfilment. Delivery fees are assessed separately from product amounts. A fee may not be refundable where inaccurate or inaccessible customer-provided details prevented a properly attempted delivery, subject always to the facts and applicable law.',
      '6. How amounts are allocated': 'Refunds are assessed by component. Product-related refunds reverse the relevant vendor product earnings. Delivery-fee refunds reverse rider earnings only to the extent the rider has not earned that entitlement. Goodwill adjustments not attributable to a vendor or rider are borne by AquaGas. Allocations must reconcile exactly to the approved refund amount and be auditable.',
      '7. Repayment method': 'Approved refunds are returned to the original payment method where possible, subject to the payment provider and applicable law. AquaGas wallet credit may be offered only where appropriate and with your informed agreement; it does not replace a cash refund where law requires repayment. Provider and bank processing times vary.',
      '8. Already-paid refunds and duplicate prevention': 'If a refund has already been paid outside the platform, our finance team may record the completed payment against the order with its amount, reason and external receipt/reference. This is reconciliation only: it does not initiate another M-PESA payment or create a second wallet credit. A reference cannot be reused for a conflicting refund, and a completed refund is not eligible for payment retry.',
      '9. Review and escalation': 'We investigate promptly and may request information needed to verify the order, payment or issue. We aim to keep you informed; payment-provider timelines vary and no fixed number of days is promised for every case, without limiting statutory deadlines. If you disagree with an outcome, ask customer care or finance to review your support case.',
      '10. Request a refund': 'Use Help & Support in the app, email info@aquagas.co.ke or call/WhatsApp +254 710 820 666. Include “Refund Request”, order number, amount, reason and payment reference if available. Keep your payment confirmation until the matter is resolved. Kenyan consumer rights remain unaffected.'
    }
  };

  @override
  Widget build(BuildContext context) {
    final Map<String, String> data = _content[policy] ?? _content['privacy']!;
    final String title = data['title']!;
    final entries = data.entries.where((e) => e.key != 'title' && e.key != 'intro').toList();
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text(title)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: <Widget>[
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: <Color>[Color(0xFF064E3B), Color(0xFF0F766E)]),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
              const Icon(Icons.verified_user_rounded, color: Colors.white, size: 28),
              const SizedBox(height: 12),
              Text(title, style: const TextStyle(color: Colors.white, fontSize: 23, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(data['intro']!, style: const TextStyle(color: Colors.white, height: 1.5)),
              const SizedBox(height: 12),
              const Text('Effective date: 26 December 2026', style: TextStyle(color: Colors.white70, fontSize: 11)),
            ]),
          ),
          const SizedBox(height: 16),
          ...entries.map((entry) => Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                Text(entry.key, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppColors.slate900)),
                const SizedBox(height: 8),
                Text(entry.value, style: const TextStyle(height: 1.55, fontSize: 13, color: AppColors.slate600)),
              ]),
            ),
          )),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('AquaGas · Nairobi, Kenya · info@aquagas.co.ke · +254 710 820 666',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: AppColors.slate500)),
          ),
        ],
      ),
    );
  }
}
