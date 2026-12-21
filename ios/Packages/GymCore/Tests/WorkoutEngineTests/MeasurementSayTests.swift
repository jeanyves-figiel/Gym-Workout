import Foundation
import Testing
@testable import WorkoutEngine

@Suite struct MeasurementSayTests {
    @Test func weightSaidToCoach() {
        #expect(MeasurementSay.parse("Enter my measurement, weight is now 66")?.weightKg == 66)
        #expect(MeasurementSay.parse("I weigh 72.5 kg")?.weightKg == 72.5)
        #expect(MeasurementSay.parse("poids 66,5")?.weightKg == 66.5)
        #expect(MeasurementSay.parse("Log 66 kg") == MeasurementSay(weightKg: 66))
        #expect(MeasurementSay.parse("weight 150 lbs today")?.weightKg == 68)
    }

    @Test func girthsSidesAndBodyFat() {
        let s = MeasurementSay.parse("log waist 82 cm, left arm 35.5 and body fat 15%")
        #expect(s == MeasurementSay(bodyFatPct: 15, girthsCm: ["waist": 82, "upperArmL": 35.5]))
        #expect(MeasurementSay.parse("15% body fat today")?.bodyFatPct == 15)
        #expect(MeasurementSay.parse("waist 32 inches")?.girthsCm["waist"] == 81.3)
        #expect(s?.summary == "body fat 15%, waist 82 cm, left upper arm 35.5 cm")
    }

    @Test func questionsAndLiftsAreLeftToCoach() {
        #expect(MeasurementSay.parse("Is my weight trending well?") == nil)
        #expect(MeasurementSay.parse("how much should my weight be at 66") == nil)
        #expect(MeasurementSay.parse("I lifted 100 kg on bench today") == nil)
        #expect(MeasurementSay.parse("my bench weight is 80") == nil)
        #expect(MeasurementSay.parse("45 min full body") == nil)
        #expect(MeasurementSay.parse("weight is now 900") == nil)
        #expect(MeasurementSay.parse("100 kg") == nil)
    }

    @Test func otherNumbersAreLeftToCoach() { // #1175
        for t in ["Chest workout 45 minutes", "my shoulder hurts since 10 days", "Swap chest day for a 30 min run", "chest workout 45",
                  "My left calf is sore after 12 km", "arms and shoulders 40 min please", "shoulder pain is 7 out of 10",
                  "arms at 18:30", "chest at 10 in the morning", "weight training 45 minutes", "my weight has been stable for 60 days",
                  "my weight was 80 last year", "today I carried 40 kg", "waist 82 cm yesterday", "left arm warm up 10"] {
            #expect(MeasurementSay.parse(t) == nil, "\(t)")
        }
        #expect(MeasurementSay.parse("my waist went down to 82 today")?.girthsCm == ["waist": 82])
        #expect(MeasurementSay.parse("neck 38 and chest 101")?.girthsCm == ["neck": 38, "chest": 101])
        #expect(MeasurementSay.parse("waist 32 in")?.girthsCm["waist"] == 81.3)
        #expect(MeasurementSay.parse("I'm 145 pounds today")?.weightKg == 65.8)
    }

    @Test func writesOntoTodaysEntry() {
        var today = BodyMeasurement(date: Date(), weightKg: 70)
        today.setGirth(.waist, 84)
        let e = MeasurementSay(weightKg: 66).applied(to: today)
        #expect(e.id == today.id && e.weightKg == 66 && e.girth(.waist) == 84)
    }
}
