import Foundation

struct Unit_: Sendable {
    let symbol: String
    let kind: String
    let toBase: @Sendable (Double) -> Double
    let fromBase: @Sendable (Double) -> Double
}

/// The unit table behind "12 stone in kg". Every unit knows its kind (conversions only work inside one kind) and how to
/// reach that kind's base unit; names are matched case-insensitively, with plurals, "sq"/"square" and "cubic" forms.
enum Units {
    private static func linear(_ symbol: String, _ kind: String, _ factor: Double) -> Unit_ {
        Unit_(symbol: symbol, kind: kind, toBase: { $0 * factor }, fromBase: { $0 / factor })
    }

    static let table: [String: Unit_] = {
        var t: [String: Unit_] = [:]
        func add(_ names: [String], _ u: Unit_) { for n in names { t[n] = u } }
        func lin(_ names: [String], _ symbol: String, _ kind: String, _ factor: Double) { add(names, linear(symbol, kind, factor)) }

        // length (metres); each also yields area (m²) and volume (m³) forms below
        let lengths: [([String], String, Double)] = [
            (["m", "meter", "meters", "metre", "metres"], "m", 1),
            (["km", "kilometer", "kilometers", "kilometre", "kilometres", "klick", "klicks"], "km", 1000),
            (["cm", "centimeter", "centimeters", "centimetre", "centimetres"], "cm", 0.01),
            (["mm", "millimeter", "millimeters", "millimetre", "millimetres"], "mm", 0.001),
            (["um", "µm", "micron", "microns", "micrometer", "micrometers", "micrometre", "micrometres"], "µm", 1e-6),
            (["nm", "nanometer", "nanometers", "nanometre", "nanometres"], "nm", 1e-9),
            (["mi", "mile", "miles"], "mi", 1609.344),
            (["ft", "foot", "feet", "foots"], "ft", 0.3048),
            (["in", "inch", "inches"], "in", 0.0254),
            (["yd", "yard", "yards"], "yd", 0.9144),
            (["furlong", "furlongs"], "furlong", 201.168),
            (["chain", "chains"], "chain", 20.1168),
            (["rod", "rods", "pole", "poles", "perch"], "rod", 5.0292),
            (["link", "links"], "link", 0.201168),
            (["fathom", "fathoms"], "fathom", 1.8288),
            (["league", "leagues"], "league", 4828.032),
            (["cable", "cables"], "cable", 185.2),
            (["nmi", "nautical mile", "nautical miles", "nauticalmile", "nauticalmiles"], "nmi", 1852),
            (["hand", "hands"], "hand", 0.1016),
            (["span", "spans"], "span", 0.2286),
            (["cubit", "cubits"], "cubit", 0.4572),
            (["thou", "mil", "mils"], "thou", 0.0000254),
            (["au", "astronomical unit", "astronomical units"], "AU", 149_597_870_700),
            (["ly", "light year", "light years", "lightyear", "lightyears", "light-year", "light-years"], "ly", 9_460_730_472_580_800),
            (["pc", "parsec", "parsecs"], "pc", 30_856_775_814_913_673),
        ]
        for (names, symbol, factor) in lengths {
            lin(names, symbol, "length", factor)
            let areaSymbol = symbol + "²", volumeSymbol = symbol + "³"
            for n in names where n.count > 2 || n == "m" || n == "km" || n == "ft" || n == "in" || n == "mi" || n == "yd" || n == "cm" || n == "mm" {
                for prefix in ["sq ", "sq. ", "square "] { lin([prefix + n], areaSymbol, "area", factor * factor) }
                lin(["cubic " + n, "cu " + n], volumeSymbol, "volume", factor * factor * factor * 1000)   // litres
                if n.count <= 2 {
                    lin([n + "2", n + "²", n + "^2"], areaSymbol, "area", factor * factor)
                    lin([n + "3", n + "³", n + "^3"], volumeSymbol, "volume", factor * factor * factor * 1000)
                }
            }
        }
        // area (m²)
        lin(["acre", "acres", "ac"], "ac", "area", 4046.8564224)
        lin(["hectare", "hectares", "ha"], "ha", "area", 10_000)
        lin(["are", "ares"], "a", "area", 100)
        lin(["rood", "roods"], "rood", "area", 1011.7141056)
        lin(["township", "townships"], "township", "area", 93_239_571.972)
        lin(["football field", "football fields", "soccer field", "soccer fields"], "football field", "area", 7140)
        lin(["tennis court", "tennis courts"], "tennis court", "area", 260.87)
        // mass (grams)
        lin(["g", "gram", "grams", "gramme", "grammes", "gm"], "g", "mass", 1)
        lin(["kg", "kilogram", "kilograms", "kilogramme", "kilogrammes", "kilo", "kilos"], "kg", "mass", 1000)
        lin(["mg", "milligram", "milligrams"], "mg", "mass", 0.001)
        lin(["µg", "ug", "mcg", "microgram", "micrograms"], "µg", "mass", 1e-6)
        lin(["t", "tonne", "tonnes", "metric ton", "metric tons", "metric tonne", "metric tonnes"], "t", "mass", 1_000_000)
        lin(["lb", "lbs", "pound", "pounds", "lbm"], "lb", "mass", 453.59237)
        lin(["oz", "ounce", "ounces"], "oz", "mass", 28.349523125)
        lin(["st", "stone", "stones"], "st", "mass", 6350.29318)
        lin(["cwt", "hundredweight", "hundredweights", "long hundredweight"], "cwt", "mass", 50802.34544)
        lin(["short hundredweight", "us hundredweight"], "short cwt", "mass", 45359.237)
        lin(["ton", "tons", "short ton", "short tons", "us ton", "us tons"], "ton", "mass", 907_184.74)
        lin(["long ton", "long tons", "imperial ton", "imperial tons", "uk ton"], "long ton", "mass", 1_016_046.9088)
        lin(["quarter", "quarters"], "qtr", "mass", 12700.58636)
        lin(["dram", "drams", "dr"], "dr", "mass", 1.7718451953125)
        lin(["grain", "grains", "gr"], "gr", "mass", 0.06479891)
        lin(["carat", "carats", "ct"], "ct", "mass", 0.2)
        lin(["troy ounce", "troy ounces", "ozt", "toz"], "oz t", "mass", 31.1034768)
        lin(["pennyweight", "pennyweights", "dwt"], "dwt", "mass", 1.55517384)
        lin(["slug", "slugs"], "slug", "mass", 14593.9029372)
        lin(["amu", "dalton", "daltons", "u"], "u", "mass", 1.66053906660e-24)
        lin(["earth mass", "earth masses"], "M⊕", "mass", 5.9722e27)
        lin(["elephant", "elephants"], "elephant", "mass", 5_000_000)
        // volume (litres)
        lin(["l", "liter", "liters", "litre", "litres"], "L", "volume", 1)
        lin(["ml", "milliliter", "milliliters", "millilitre", "millilitres", "cc"], "mL", "volume", 0.001)
        lin(["cl", "centiliter", "centiliters", "centilitre", "centilitres"], "cL", "volume", 0.01)
        lin(["dl", "deciliter", "deciliters", "decilitre", "decilitres"], "dL", "volume", 0.1)
        lin(["µl", "ul", "microliter", "microliters", "microlitre", "microlitres"], "µL", "volume", 1e-6)
        lin(["gal", "gallon", "gallons", "us gallon", "us gallons", "gal us"], "gal", "volume", 3.785411784)
        lin(["imperial gallon", "imperial gallons", "uk gallon", "uk gallons", "gal uk", "imp gal"], "imp gal", "volume", 4.54609)
        lin(["qt", "quart", "quarts", "us quart", "us quarts"], "qt", "volume", 0.946352946)
        lin(["imperial quart", "imperial quarts", "uk quart", "uk quarts"], "imp qt", "volume", 1.1365225)
        lin(["pt", "pint", "pints", "us pint", "us pints"], "pt", "volume", 0.473176473)
        lin(["imperial pint", "imperial pints", "uk pint", "uk pints", "imp pt"], "imp pt", "volume", 0.56826125)
        lin(["cup", "cups", "us cup", "us cups"], "cup", "volume", 0.2365882365)
        lin(["metric cup", "metric cups"], "metric cup", "volume", 0.25)
        lin(["imperial cup", "imperial cups", "uk cup", "uk cups"], "imp cup", "volume", 0.284130625)
        lin(["floz", "fl oz", "fl. oz", "fluid ounce", "fluid ounces", "us fluid ounce", "us fluid ounces", "us fl oz"], "fl oz", "volume", 0.0295735295625)
        lin(["imperial fluid ounce", "imperial fluid ounces", "imperial fl oz", "imp fl oz", "uk fl oz"], "imp fl oz", "volume", 0.0284130625)
        lin(["tbsp", "tablespoon", "tablespoons", "tbs", "tbl"], "tbsp", "volume", 0.01478676478125)
        lin(["tsp", "teaspoon", "teaspoons"], "tsp", "volume", 0.00492892159375)
        lin(["gill", "gills"], "gill", "volume", 0.1182941183)
        lin(["bbl", "barrel", "barrels", "oil barrel", "oil barrels"], "bbl", "volume", 158.987294928)
        lin(["bushel", "bushels", "bu"], "bu", "volume", 35.23907016688)
        lin(["peck", "pecks"], "peck", "volume", 8.80976754172)
        lin(["m3", "m³", "cubic meter", "cubic meters", "cubic metre", "cubic metres"], "m³", "volume", 1000)
        lin(["shot", "shots", "jigger"], "shot", "volume", 0.0443602943)
        lin(["pony", "ponies"], "pony", "volume", 0.0295735295625)
        lin(["swimming pool", "swimming pools", "olympic pool", "olympic pools"], "pool", "volume", 2_500_000)
        // data (bytes)
        lin(["bit", "bits"], "bit", "data", 0.125)
        lin(["b", "byte", "bytes"], "B", "data", 1)
        lin(["kb", "kilobyte", "kilobytes"], "KB", "data", 1000)
        lin(["mb", "megabyte", "megabytes"], "MB", "data", 1_000_000)
        lin(["gb", "gigabyte", "gigabytes", "gig", "gigs"], "GB", "data", 1_000_000_000)
        lin(["tb", "terabyte", "terabytes"], "TB", "data", 1_000_000_000_000)
        lin(["pb", "petabyte", "petabytes"], "PB", "data", 1e15)
        lin(["kib", "kibibyte", "kibibytes"], "KiB", "data", 1024)
        lin(["mib", "mebibyte", "mebibytes"], "MiB", "data", 1_048_576)
        lin(["gib", "gibibyte", "gibibytes"], "GiB", "data", 1_073_741_824)
        lin(["tib", "tebibyte", "tebibytes"], "TiB", "data", 1_099_511_627_776)
        lin(["kbit", "kbits", "kilobit", "kilobits", "kb/s"], "kbit", "data", 125)
        lin(["mbit", "mbits", "megabit", "megabits", "mb/s"], "Mbit", "data", 125_000)
        lin(["gbit", "gbits", "gigabit", "gigabits", "gb/s"], "Gbit", "data", 125_000_000)
        // time (seconds)
        lin(["ns", "nanosecond", "nanoseconds"], "ns", "time", 1e-9)
        lin(["µs", "us", "microsecond", "microseconds"], "µs", "time", 1e-6)
        lin(["ms", "millisecond", "milliseconds", "msec", "msecs"], "ms", "time", 0.001)
        lin(["s", "sec", "secs", "second", "seconds"], "s", "time", 1)
        lin(["min", "mins", "minute", "minutes"], "min", "time", 60)
        lin(["h", "hr", "hrs", "hour", "hours"], "h", "time", 3600)
        lin(["d", "day", "days"], "d", "time", 86400)
        lin(["wk", "wks", "week", "weeks"], "wk", "time", 604_800)
        lin(["fortnight", "fortnights"], "fortnight", "time", 1_209_600)
        lin(["month", "months", "mo", "mos"], "mo", "time", 2_629_746)
        lin(["year", "years", "yr", "yrs", "y"], "yr", "time", 31_556_952)
        lin(["decade", "decades"], "decade", "time", 315_569_520)
        lin(["century", "centuries"], "century", "time", 3_155_695_200)
        lin(["millennium", "millennia", "millenniums"], "millennium", "time", 31_556_952_000)
        lin(["jiffy", "jiffies"], "jiffy", "time", 1.0 / 60)
        lin(["shake", "shakes"], "shake", "time", 1e-8)
        // speed (m/s)
        lin(["mph", "mi/h", "miles per hour", "mile per hour", "miles/hour", "mile/hour"], "mph", "speed", 0.44704)
        lin(["kph", "km/h", "kmh", "kmph", "kilometers per hour", "kilometres per hour", "kilometer per hour", "kilometre per hour", "km/hr", "kph."], "km/h", "speed", 1000.0 / 3600)
        lin(["m/s", "mps", "meters per second", "metres per second", "meter per second", "metre per second"], "m/s", "speed", 1)
        lin(["ft/s", "fps", "feet per second", "foot per second"], "ft/s", "speed", 0.3048)
        lin(["kn", "kt", "kts", "knot", "knots"], "kn", "speed", 1852.0 / 3600)
        lin(["mach"], "Mach", "speed", 340.29)
        lin(["speed of light", "lightspeed"], "c", "speed", 299_792_458)
        // energy (joules)
        lin(["j", "joule", "joules"], "J", "energy", 1)
        lin(["kj", "kilojoule", "kilojoules"], "kJ", "energy", 1000)
        lin(["mj", "megajoule", "megajoules"], "MJ", "energy", 1_000_000)
        lin(["cal", "calorie", "calories"], "cal", "energy", 4.184)
        lin(["kcal", "kilocalorie", "kilocalories", "food calorie", "food calories", "big calorie"], "kcal", "energy", 4184)
        lin(["wh", "watt hour", "watt hours", "watt-hour", "watt-hours"], "Wh", "energy", 3600)
        lin(["kwh", "kilowatt hour", "kilowatt hours", "kilowatt-hour", "kilowatt-hours"], "kWh", "energy", 3_600_000)
        lin(["btu", "btus"], "BTU", "energy", 1055.05585262)
        lin(["ev", "electronvolt", "electronvolts"], "eV", "energy", 1.602176634e-19)
        lin(["ft lb", "ft-lb", "foot pound", "foot pounds", "foot-pound", "foot-pounds", "ftlb"], "ft·lb", "energy", 1.3558179483314)
        lin(["therm", "therms"], "thm", "energy", 105_505_585.262)
        lin(["tnt", "ton of tnt", "tons of tnt"], "t TNT", "energy", 4.184e9)
        // power (watts)
        lin(["w", "watt", "watts"], "W", "power", 1)
        lin(["kw", "kilowatt", "kilowatts"], "kW", "power", 1000)
        lin(["mw", "megawatt", "megawatts"], "MW", "power", 1_000_000)
        lin(["gw", "gigawatt", "gigawatts"], "GW", "power", 1e9)
        lin(["hp", "horsepower", "horse power", "bhp"], "hp", "power", 745.69987158227)
        lin(["ps", "metric horsepower", "pferdestärke", "cv"], "PS", "power", 735.49875)
        // pressure (pascals)
        lin(["pa", "pascal", "pascals"], "Pa", "pressure", 1)
        lin(["hpa", "hectopascal", "hectopascals"], "hPa", "pressure", 100)
        lin(["kpa", "kilopascal", "kilopascals"], "kPa", "pressure", 1000)
        lin(["mpa", "megapascal", "megapascals"], "MPa", "pressure", 1_000_000)
        lin(["bar", "bars"], "bar", "pressure", 100_000)
        lin(["mbar", "millibar", "millibars"], "mbar", "pressure", 100)
        lin(["psi", "pounds per square inch", "pound per square inch"], "psi", "pressure", 6894.757293168)
        lin(["atm", "atmosphere", "atmospheres"], "atm", "pressure", 101_325)
        lin(["mmhg", "torr"], "mmHg", "pressure", 133.322387415)
        lin(["inhg", "inches of mercury"], "inHg", "pressure", 3386.389)
        // force (newtons)
        lin(["n", "newton", "newtons"], "N", "force", 1)
        lin(["kilonewton", "kilonewtons"], "kN", "force", 1000)
        lin(["lbf", "pound force", "pounds force", "pound-force"], "lbf", "force", 4.4482216152605)
        lin(["kgf", "kilogram force", "kilograms force"], "kgf", "force", 9.80665)
        lin(["dyne", "dynes"], "dyn", "force", 1e-5)
        // angle (degrees)
        lin(["deg", "degree", "degrees", "°"], "°", "angle", 1)
        lin(["rad", "radian", "radians"], "rad", "angle", 180 / Double.pi)
        lin(["grad", "gradian", "gradians", "gon"], "grad", "angle", 0.9)
        lin(["arcmin", "arcminute", "arcminutes"], "′", "angle", 1.0 / 60)
        lin(["arcsec", "arcsecond", "arcseconds"], "″", "angle", 1.0 / 3600)
        lin(["turn", "turns", "revolution", "revolutions", "rev"], "turn", "angle", 360)
        // frequency (hertz)
        lin(["hz", "hertz"], "Hz", "frequency", 1)
        lin(["khz", "kilohertz"], "kHz", "frequency", 1000)
        lin(["mhz", "megahertz"], "MHz", "frequency", 1_000_000)
        lin(["ghz", "gigahertz"], "GHz", "frequency", 1e9)
        lin(["rpm", "revolutions per minute"], "rpm", "frequency", 1.0 / 60)
        // fuel economy (km per litre as base; mpg figures are reciprocal to L/100 km)
        lin(["mpg", "mpg us", "miles per gallon", "mile per gallon", "mi/gal"], "mpg", "fuel economy", 1.609344 / 3.785411784)
        lin(["mpg uk", "mpg imperial", "imperial mpg", "mpg imp"], "mpg (UK)", "fuel economy", 1.609344 / 4.54609)
        lin(["km/l", "kmpl", "kilometers per liter", "kilometres per litre"], "km/L", "fuel economy", 1)
        add(["l/100km", "l/100 km", "lp100km", "liters per 100 km", "litres per 100 km", "litres per 100km", "liters per 100km"],
            Unit_(symbol: "L/100 km", kind: "fuel economy", toBase: { $0 == 0 ? .infinity : 100 / $0 }, fromBase: { $0 == 0 ? .infinity : 100 / $0 }))
        // temperature (kelvin)
        add(["c", "°c", "celsius", "centigrade", "deg c", "degrees c", "degrees celsius", "degree celsius"],
            Unit_(symbol: "°C", kind: "temperature", toBase: { $0 + 273.15 }, fromBase: { $0 - 273.15 }))
        add(["f", "°f", "fahrenheit", "deg f", "degrees f", "degrees fahrenheit", "degree fahrenheit"],
            Unit_(symbol: "°F", kind: "temperature", toBase: { ($0 - 32) * 5 / 9 + 273.15 }, fromBase: { ($0 - 273.15) * 9 / 5 + 32 }))
        add(["k", "kelvin", "kelvins"], Unit_(symbol: "K", kind: "temperature", toBase: { $0 }, fromBase: { $0 }))
        add(["r", "°r", "deg r", "rankine"], Unit_(symbol: "°R", kind: "temperature", toBase: { $0 * 5 / 9 }, fromBase: { $0 * 9 / 5 }))
        return t
    }()

    static func lookup(_ name: String) -> Unit_? {
        let key = normalise(name)
        if let u = table[key] { return u }
        // Plural forms: "stones", "inches", "centuries", "fluid ounces".
        if key.hasSuffix("ies"), let u = table[String(key.dropLast(3)) + "y"] { return u }
        if key.hasSuffix("es"), let u = table[String(key.dropLast(2))] { return u }
        if key.hasSuffix("s"), let u = table[String(key.dropLast())] { return u }
        // "per" phrasing: "km per hour" -> "km/h"
        if key.contains(" per "), let u = table[key.replacingOccurrences(of: " per ", with: "/")] { return u }
        return nil
    }

    private static func normalise(_ name: String) -> String {
        var key = name.lowercased().trimmingCharacters(in: .whitespaces)
        if key.hasPrefix("the ") { key.removeFirst(4) }
        if key.hasPrefix("a ") { key.removeFirst(2) }
        key = key.replacingOccurrences(of: "°", with: key.count > 1 ? "deg " : "°").replacingOccurrences(of: "  ", with: " ")
        if key.hasSuffix(".") { key.removeLast() }
        return key.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
