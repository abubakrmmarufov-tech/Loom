const REQUIRED: [&str; 4] = ["open", "resize", "close", "reopen"];

#[derive(Default)]
pub struct Traces(Vec<&'static str>);

impl Traces {
    pub fn record(&mut self, name: &'static str) {
        println!("{name}");
        self.0.push(name);
    }

    pub fn missing(&self) -> usize {
        let missing = REQUIRED
            .iter()
            .filter(|name| !self.0.contains(name))
            .count();
        println!("missing traces: {missing}");
        missing
    }
}
