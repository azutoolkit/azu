User.where { nmae == "Ada" }  # misspelled column
User.where { age == "forty" } # a String compared with an Int32 column
